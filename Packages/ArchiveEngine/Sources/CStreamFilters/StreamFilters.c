#include "CStreamFilters.h"

#include <brotli/decode.h>
#include <brotli/encode.h>
#include <compression.h>
#include <errno.h>
#include <lz4frame.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <zstd.h>

#define CSF_IN_CHUNK (64 * 1024)
#define CSF_OUT_CHUNK (256 * 1024)

typedef struct {
    char *error;
    size_t errorSize;
    CSFProgressCallback progress;
    CSFCheckCallback shouldCancel;
    void *context;
    uint64_t processed;
} CSFState;

static void csf_set_sigpipe(void) { signal(SIGPIPE, SIG_IGN); }

static void csf_ignore_sigpipe(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, csf_set_sigpipe);
}

static int csf_fail(CSFState *state, const char *message) {
    if (state->error && state->errorSize > 0) {
        snprintf(state->error, state->errorSize, "%s", message);
    }
    return -1;
}

static int csf_fail_errno(CSFState *state, const char *prefix) {
    char message[160];
    snprintf(message, sizeof(message), "%s: %s", prefix, strerror(errno));
    return csf_fail(state, message);
}

static int csf_check_cancel(CSFState *state) {
    if (state->shouldCancel && state->shouldCancel(state->context) != 0) {
        return csf_fail(state, "操作已取消");
    }
    return 0;
}

static int csf_tick(CSFState *state, size_t bytes) {
    state->processed += bytes;
    if (state->progress && state->progress(state->processed, state->context) != 0) {
        return csf_fail(state, "操作已取消");
    }
    return csf_check_cancel(state);
}

static ssize_t csf_read_fd(int fd, uint8_t *buffer, size_t count) {
    for (;;) {
        ssize_t result = read(fd, buffer, count);
        if (result < 0 && errno == EINTR) continue;
        return result;
    }
}

static int csf_write_all(CSFState *state, int fd, const uint8_t *buffer, size_t count) {
    size_t offset = 0;
    while (offset < count) {
        ssize_t written = write(fd, buffer + offset, count - offset);
        if (written < 0) {
            if (errno == EINTR) continue;
            return csf_fail_errno(state, "写入压缩流失败");
        }
        if (written == 0) return csf_fail(state, "写入压缩流提前结束");
        offset += (size_t)written;
    }
    return 0;
}

static int csf_zstd_compress(CSFState *state, int level, int inputFD, int outputFD,
                             uint8_t *inBuf, uint8_t *outBuf) {
    ZSTD_CCtx *ctx = ZSTD_createCCtx();
    if (!ctx) return csf_fail(state, "无法初始化 Zstandard 编码器");
    int rc = 0;
    if (ZSTD_isError(ZSTD_CCtx_setParameter(ctx, ZSTD_c_compressionLevel, level)) ||
        ZSTD_isError(ZSTD_CCtx_setParameter(ctx, ZSTD_c_checksumFlag, 1))) {
        rc = csf_fail(state, "Zstandard 压缩参数无效");
        goto done;
    }
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    for (;;) {
        if (inPos == inSize && !eof) {
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取源文件失败"); goto done; }
            if (n == 0) eof = 1;
            else { inSize = (size_t)n; inPos = 0; }
        }
        ZSTD_inBuffer input = { inBuf, inSize, inPos };
        ZSTD_outBuffer output = { outBuf, CSF_OUT_CHUNK, 0 };
        size_t ret = ZSTD_compressStream2(ctx, &output, &input, eof ? ZSTD_e_end : ZSTD_e_continue);
        if (ZSTD_isError(ret)) { rc = csf_fail(state, ZSTD_getErrorName(ret)); goto done; }
        inPos = input.pos;
        if (output.pos > 0 && csf_write_all(state, outputFD, outBuf, output.pos) != 0) { rc = -1; goto done; }
        if (eof && ret == 0) break;
        if (!eof && inPos == inSize && csf_tick(state, inSize) != 0) { rc = -1; goto done; }
    }
done:
    ZSTD_freeCCtx(ctx);
    return rc;
}

static int csf_zstd_decompress(CSFState *state, int inputFD, int outputFD,
                               uint8_t *inBuf, uint8_t *outBuf) {
    ZSTD_DCtx *ctx = ZSTD_createDCtx();
    if (!ctx) return csf_fail(state, "无法初始化 Zstandard 解码器");
    int rc = 0;
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    for (;;) {
        if (inPos == inSize && !eof) {
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取压缩文件失败"); goto done; }
            if (n == 0) eof = 1;
            else { inPos = 0; inSize = (size_t)n; }
        }
        ZSTD_inBuffer input = { inBuf, inSize, inPos };
        ZSTD_outBuffer output = { outBuf, CSF_OUT_CHUNK, 0 };
        size_t ret = ZSTD_decompressStream(ctx, &output, &input);
        if (ZSTD_isError(ret)) { rc = csf_fail(state, ZSTD_getErrorName(ret)); goto done; }
        inPos = input.pos;
        if (output.pos > 0 && csf_write_all(state, outputFD, outBuf, output.pos) != 0) { rc = -1; goto done; }
        if (output.pos > 0 && csf_tick(state, output.pos) != 0) { rc = -1; goto done; }
        if (ret == 0 && inPos == inSize) break;
        if (eof && inPos == inSize && output.pos == 0) {
            rc = csf_fail(state, "Zstandard 流不完整");
            goto done;
        }
    }
done:
    ZSTD_freeDCtx(ctx);
    return rc;
}

static int csf_lz4_compress(CSFState *state, int level, int inputFD, int outputFD,
                            uint8_t *inBuf, uint8_t *outBuf) {
    LZ4F_compressionContext_t ctx = NULL;
    size_t created = LZ4F_createCompressionContext(&ctx, LZ4F_VERSION);
    if (LZ4F_isError(created) || !ctx) return csf_fail(state, "无法初始化 LZ4 编码器");
    int rc = 0;
    LZ4F_preferences_t prefs = LZ4F_INIT_PREFERENCES;
    prefs.compressionLevel = level;
    prefs.frameInfo.blockMode = LZ4F_blockLinked;
    prefs.frameInfo.contentChecksumFlag = LZ4F_contentChecksumEnabled;
    prefs.frameInfo.blockSizeID = LZ4F_max4MB;
    size_t header = LZ4F_compressBegin(ctx, outBuf, CSF_OUT_CHUNK, &prefs);
    if (LZ4F_isError(header)) { rc = csf_fail(state, LZ4F_getErrorName(header)); goto done; }
    if (csf_write_all(state, outputFD, outBuf, header) != 0) { rc = -1; goto done; }
    for (;;) {
        ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
        if (n < 0) { rc = csf_fail_errno(state, "读取源文件失败"); goto done; }
        int isEnd = (n == 0);
        size_t produced = isEnd
            ? LZ4F_compressEnd(ctx, outBuf, CSF_OUT_CHUNK, NULL)
            : LZ4F_compressUpdate(ctx, outBuf, CSF_OUT_CHUNK, inBuf, (size_t)n, NULL);
        if (LZ4F_isError(produced)) { rc = csf_fail(state, LZ4F_getErrorName(produced)); goto done; }
        if (produced > 0 && csf_write_all(state, outputFD, outBuf, produced) != 0) { rc = -1; goto done; }
        if (isEnd) break;
        if (csf_tick(state, (size_t)n) != 0) { rc = -1; goto done; }
    }
done:
    LZ4F_freeCompressionContext(ctx);
    return rc;
}

static int csf_lz4_decompress(CSFState *state, int inputFD, int outputFD,
                              uint8_t *inBuf, uint8_t *outBuf) {
    LZ4F_dctx *ctx = NULL;
    size_t created = LZ4F_createDecompressionContext(&ctx, LZ4F_VERSION);
    if (LZ4F_isError(created) || !ctx) return csf_fail(state, "无法初始化 LZ4 解码器");
    int rc = 0;
    size_t inPos = 0, inSize = 0;
    int anyFrame = 0;
    for (;;) {
        if (inPos == inSize) {
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取压缩文件失败"); goto done; }
            if (n == 0) break;
            inPos = 0;
            inSize = (size_t)n;
        }
        size_t dstSize = CSF_OUT_CHUNK;
        size_t srcSize = inSize - inPos;
        size_t ret = LZ4F_decompress(ctx, outBuf, &dstSize, inBuf + inPos, &srcSize, NULL);
        if (LZ4F_isError(ret)) { rc = csf_fail(state, LZ4F_getErrorName(ret)); goto done; }
        inPos += srcSize;
        if (dstSize > 0 && csf_write_all(state, outputFD, outBuf, dstSize) != 0) { rc = -1; goto done; }
        if (dstSize > 0 && csf_tick(state, dstSize) != 0) { rc = -1; goto done; }
        if (ret == 0) anyFrame = 1;
    }
    if (!anyFrame) rc = csf_fail(state, "LZ4 流为空");
done:
    LZ4F_freeDecompressionContext(ctx);
    return rc;
}

static int csf_brotli_compress(CSFState *state, int level, int inputFD, int outputFD,
                               uint8_t *inBuf, uint8_t *outBuf) {
    BrotliEncoderState *enc = BrotliEncoderCreateInstance(NULL, NULL, NULL);
    if (!enc) return csf_fail(state, "无法初始化 Brotli 编码器");
    int rc = 0;
    if (!BrotliEncoderSetParameter(enc, BROTLI_PARAM_QUALITY, (uint32_t)(level * 11 / 9))) {
        rc = csf_fail(state, "Brotli 压缩参数无效");
        goto done;
    }
    if (!BrotliEncoderSetParameter(enc, BROTLI_PARAM_LGWIN, 22)) {
        rc = csf_fail(state, "Brotli 窗口参数无效");
        goto done;
    }
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    for (;;) {
        if (inPos == inSize && !eof) {
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取源文件失败"); goto done; }
            if (n == 0) eof = 1;
            else { inPos = 0; inSize = (size_t)n; }
        }
        const uint8_t *nextIn = inBuf + inPos;
        size_t availIn = inSize - inPos;
        uint8_t *nextOut = outBuf;
        size_t availOut = CSF_OUT_CHUNK;
        BrotliEncoderOperation op = eof ? BROTLI_OPERATION_FINISH : BROTLI_OPERATION_PROCESS;
        if (!BrotliEncoderCompressStream(enc, op, &availIn, &nextIn, &availOut, &nextOut, NULL)) {
            rc = csf_fail(state, "Brotli 压缩失败");
            goto done;
        }
        size_t consumed = (size_t)(nextIn - (inBuf + inPos));
        size_t produced = CSF_OUT_CHUNK - availOut;
        inPos += consumed;
        if (produced > 0 && csf_write_all(state, outputFD, outBuf, produced) != 0) { rc = -1; goto done; }
        if (eof && BrotliEncoderIsFinished(enc)) break;
        if (eof && consumed == 0 && produced == 0) { rc = csf_fail(state, "Brotli 压缩未结束"); goto done; }
        if (!eof && inPos == inSize && csf_tick(state, inSize) != 0) { rc = -1; goto done; }
    }
done:
    BrotliEncoderDestroyInstance(enc);
    return rc;
}

static int csf_brotli_decompress(CSFState *state, int inputFD, int outputFD,
                                 uint8_t *inBuf, uint8_t *outBuf) {
    BrotliDecoderState *dec = BrotliDecoderCreateInstance(NULL, NULL, NULL);
    if (!dec) return csf_fail(state, "无法初始化 Brotli 解码器");
    int rc = 0;
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    for (;;) {
        if (inPos == inSize) {
            if (eof) break;
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取压缩文件失败"); goto done; }
            if (n == 0) { eof = 1; continue; }
            inPos = 0;
            inSize = (size_t)n;
        }
        const uint8_t *nextIn = inBuf + inPos;
        size_t availIn = inSize - inPos;
        uint8_t *nextOut = outBuf;
        size_t availOut = CSF_OUT_CHUNK;
        BrotliDecoderResult result = BrotliDecoderDecompressStream(
            dec, &availIn, &nextIn, &availOut, &nextOut, NULL);
        size_t consumed = (size_t)(nextIn - (inBuf + inPos));
        size_t produced = CSF_OUT_CHUNK - availOut;
        inPos += consumed;
        if (produced > 0) {
            if (csf_write_all(state, outputFD, outBuf, produced) != 0) { rc = -1; goto done; }
            if (csf_tick(state, produced) != 0) { rc = -1; goto done; }
        }
        if (result == BROTLI_DECODER_RESULT_ERROR) {
            const char *detail = BrotliDecoderErrorString(BrotliDecoderGetErrorCode(dec));
            char message[160];
            snprintf(message, sizeof(message), "Brotli 解压失败: %s", detail ? detail : "未知错误");
            rc = csf_fail(state, message);
            goto done;
        }
        if (result == BROTLI_DECODER_RESULT_SUCCESS) {
            // 允许拼接流：剩余输入继续交给同一解码器。
            if (inPos == inSize) {
                if (eof) break;
                continue;
            }
            continue;
        }
        if (result == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT && eof && inPos == inSize) {
            rc = csf_fail(state, "Brotli 流不完整");
            goto done;
        }
    }
done:
    BrotliDecoderDestroyInstance(dec);
    return rc;
}

static int csf_lzfse_compress(CSFState *state, int inputFD, int outputFD,
                              uint8_t *inBuf, uint8_t *outBuf) {
    compression_stream stream;
    if (compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_LZFSE) != COMPRESSION_STATUS_OK) {
        return csf_fail(state, "无法初始化 LZFSE 编码器");
    }
    int rc = 0;
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    for (;;) {
        if (inPos == inSize && !eof) {
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取源文件失败"); goto done; }
            if (n == 0) eof = 1;
            else { inPos = 0; inSize = (size_t)n; }
        }
        stream.src_ptr = inBuf + inPos;
        stream.src_size = inSize - inPos;
        stream.dst_ptr = outBuf;
        stream.dst_size = CSF_OUT_CHUNK;
        compression_status status = compression_stream_process(&stream, eof ? COMPRESSION_STREAM_FINALIZE : 0);
        if (status == COMPRESSION_STATUS_ERROR) { rc = csf_fail(state, "LZFSE 编码失败"); goto done; }
        size_t consumed = (inSize - inPos) - stream.src_size;
        size_t produced = CSF_OUT_CHUNK - stream.dst_size;
        inPos += consumed;
        if (produced > 0 && csf_write_all(state, outputFD, outBuf, produced) != 0) { rc = -1; goto done; }
        if (consumed > 0 && csf_tick(state, consumed) != 0) { rc = -1; goto done; }
        if (eof && status == COMPRESSION_STATUS_END) break;
        if (eof && consumed == 0 && produced == 0) { rc = csf_fail(state, "LZFSE 编码未结束"); goto done; }
    }
done:
    compression_stream_destroy(&stream);
    return rc;
}

static int csf_lzfse_decompress(CSFState *state, int inputFD, int outputFD,
                                uint8_t *inBuf, uint8_t *outBuf) {
    compression_stream stream;
    if (compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE) != COMPRESSION_STATUS_OK) {
        return csf_fail(state, "无法初始化 LZFSE 解码器");
    }
    int rc = 0;
    size_t inPos = 0, inSize = 0;
    int eof = 0;
    size_t totalInput = 0;
    for (;;) {
        if (inPos == inSize) {
            if (eof) break;
            ssize_t n = csf_read_fd(inputFD, inBuf, CSF_IN_CHUNK);
            if (n < 0) { rc = csf_fail_errno(state, "读取压缩文件失败"); goto done; }
            if (n == 0) eof = 1;
            else { inPos = 0; inSize = (size_t)n; totalInput += (size_t)n; }
        }
        stream.src_ptr = inBuf + inPos;
        stream.src_size = inSize - inPos;
        stream.dst_ptr = outBuf;
        stream.dst_size = CSF_OUT_CHUNK;
        compression_status status = compression_stream_process(&stream, eof ? COMPRESSION_STREAM_FINALIZE : 0);
        if (status == COMPRESSION_STATUS_ERROR) { rc = csf_fail(state, "LZFSE 解压失败"); goto done; }
        size_t consumed = (inSize - inPos) - stream.src_size;
        size_t produced = CSF_OUT_CHUNK - stream.dst_size;
        inPos += consumed;
        if (produced > 0) {
            if (csf_write_all(state, outputFD, outBuf, produced) != 0) { rc = -1; goto done; }
            if (csf_tick(state, produced) != 0) { rc = -1; goto done; }
        }
        if (eof && status == COMPRESSION_STATUS_END) break;
        if (eof && totalInput == 0) break;
        if (eof && consumed == 0 && produced == 0) { rc = csf_fail(state, "LZFSE 流不完整"); goto done; }
    }
done:
    compression_stream_destroy(&stream);
    return rc;
}

int CSFCompressStream(CSFAlgorithm algorithm, int level,
                      int inputFD, int outputFD,
                      CSFProgressCallback progress, CSFCheckCallback shouldCancel,
                      void *context, char *errorBuffer, size_t errorBufferSize) {
    csf_ignore_sigpipe();
    CSFState state = { errorBuffer, errorBufferSize, progress, shouldCancel, context, 0 };
    uint8_t *inBuf = malloc(CSF_IN_CHUNK);
    uint8_t *outBuf = malloc(CSF_OUT_CHUNK);
    if (!inBuf || !outBuf) {
        free(inBuf);
        free(outBuf);
        return csf_fail(&state, "内存不足");
    }
    int rc;
    switch (algorithm) {
        case CSFAlgorithmZstd:
            rc = csf_zstd_compress(&state, level, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmLz4:
            rc = csf_lz4_compress(&state, level, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmBrotli:
            rc = csf_brotli_compress(&state, level, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmLzfse:
            rc = csf_lzfse_compress(&state, inputFD, outputFD, inBuf, outBuf);
            break;
        default:
            rc = csf_fail(&state, "不支持的压缩过滤器");
            break;
    }
    free(inBuf);
    free(outBuf);
    return rc;
}

int CSFDecompressStream(CSFAlgorithm algorithm,
                        int inputFD, int outputFD,
                        CSFProgressCallback progress, CSFCheckCallback shouldCancel,
                        void *context, char *errorBuffer, size_t errorBufferSize) {
    csf_ignore_sigpipe();
    CSFState state = { errorBuffer, errorBufferSize, progress, shouldCancel, context, 0 };
    uint8_t *inBuf = malloc(CSF_IN_CHUNK);
    uint8_t *outBuf = malloc(CSF_OUT_CHUNK);
    if (!inBuf || !outBuf) {
        free(inBuf);
        free(outBuf);
        return csf_fail(&state, "内存不足");
    }
    int rc;
    switch (algorithm) {
        case CSFAlgorithmZstd:
            rc = csf_zstd_decompress(&state, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmLz4:
            rc = csf_lz4_decompress(&state, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmBrotli:
            rc = csf_brotli_decompress(&state, inputFD, outputFD, inBuf, outBuf);
            break;
        case CSFAlgorithmLzfse:
            rc = csf_lzfse_decompress(&state, inputFD, outputFD, inBuf, outBuf);
            break;
        default:
            rc = csf_fail(&state, "不支持的压缩过滤器");
            break;
    }
    free(inBuf);
    free(outBuf);
    return rc;
}
