#ifndef PAPER_THEATRE_BRIDGE_H
#define PAPER_THEATRE_BRIDGE_H
#include <zlib.h>

// ZIP stores raw DEFLATE blocks without the usual zlib envelope.
static inline int expandEPUB(const unsigned char *input, unsigned inputSize,
                             unsigned char *output, unsigned outputSize,
                             unsigned method, unsigned checksum) {
    if (!input || !output) return 0;
    if (method == 8) {
        z_stream s = {0};
        s.next_in = (Bytef *)input;
        s.avail_in = inputSize;
        s.next_out = output;
        s.avail_out = outputSize;
        if (inflateInit2(&s, -MAX_WBITS) != Z_OK) return 0;
        int rc = inflate(&s, Z_FINISH);
        inflateEnd(&s);
        if (rc != Z_STREAM_END || s.total_out != outputSize) return 0;
    } else if (method == 0 && inputSize == outputSize) {
        for (unsigned i = 0; i < outputSize; i++) output[i] = input[i];
    } else return 0;
    return crc32(0, output, outputSize) == checksum;
}

#endif
