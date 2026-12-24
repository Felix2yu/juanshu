#ifndef CSTREAM_FILTERS_H
#define CSTREAM_FILTERS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    CSFAlgorithmZstd = 0,
    CSFAlgorithmLz4 = 1,
    CSFAlgorithmBrotli = 2,
    CSFAlgorithmLzfse = 3
} CSFAlgorithm;

/// 返回非 0 表示中止（视为取消）。
typedef int (*CSFCheckCallback)(void *context);
/// 每处理一块数据后调用；返回非 0 表示中止。
typedef int (*CSFProgressCallback)(uint64_t processedBytes, void *context);

/// 从 inputFD 流式读取并编码到 outputFD。成功返回 0，失败返回 -1 并填写 errorBuffer。
int CSFCompressStream(CSFAlgorithm algorithm, int level,
                      int inputFD, int outputFD,
                      CSFProgressCallback progress, CSFCheckCallback shouldCancel,
                      void *context, char *errorBuffer, size_t errorBufferSize);

/// 从 inputFD 流式读取并解码到 outputFD。成功返回 0，失败返回 -1 并填写 errorBuffer。
int CSFDecompressStream(CSFAlgorithm algorithm,
                        int inputFD, int outputFD,
                        CSFProgressCallback progress, CSFCheckCallback shouldCancel,
                        void *context, char *errorBuffer, size_t errorBufferSize);

#ifdef __cplusplus
}
#endif

#endif
