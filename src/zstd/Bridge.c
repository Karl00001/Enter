#include "zstd.h"
#include "Bridge.h"
#include <stdlib.h>
size_t notebookDecompress(const void *src, size_t size, void **out) {
    ZSTD_DStream *stream = ZSTD_createDStream();
    if (!stream) return 0;
    size_t cap = 1024 * 1024, n = 0;
    void *buf = malloc(cap);
    ZSTD_inBuffer input = {src,size,0};
    if (!buf || ZSTD_isError(ZSTD_initDStream(stream)) ||
        ZSTD_isError(ZSTD_DCtx_setParameter(stream,ZSTD_d_windowLogMax,27))) goto error;
    while (1) {
        ZSTD_outBuffer output = {buf,cap,n};
        size_t left=ZSTD_decompressStream(stream,&output,&input);
        if (ZSTD_isError(left)) goto error;
        n=output.pos;
        if (left==0 && input.pos==size && n>0) break;
        if (n==cap && cap < 512u*1024*1024) {
            cap*=2;
            void *next=realloc(buf,cap);
            if (!next) goto error;
            buf=next;
        } else if(n==cap || input.pos==size) goto error;
    }
    ZSTD_freeDStream(stream);
    *out=buf;
    return n;
error:
    free(buf);
    ZSTD_freeDStream(stream);
    return 0;
}
