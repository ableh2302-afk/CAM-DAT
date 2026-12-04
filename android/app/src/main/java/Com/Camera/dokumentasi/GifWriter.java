package Com.Camera.dokumentasi;

import java.io.ByteArrayOutputStream;
import java.util.ArrayList;

/** Pembuat GIF animasi (palet global 256 warna dengan median-cut + kompresi LZW). Murni Java. */
public final class GifWriter {
    private final int w, h, delayCs;
    private final ArrayList<int[]> frames = new ArrayList<>();

    public GifWriter(int w, int h, int delayCs) {
        this.w = w;
        this.h = h;
        this.delayCs = Math.max(2, delayCs);
    }

    public void addFrame(int[] argb) {
        frames.add(argb);
    }

    public byte[] finish() {
        int[] palette = buildPalette();
        short[] cache = new short[32768];
        java.util.Arrays.fill(cache, (short) -1);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        writeAscii(out, "GIF89a");
        writeShort(out, w);
        writeShort(out, h);
        out.write(0xF7); // global color table, 256 warna
        out.write(0);
        out.write(0);
        for (int i = 0; i < 256; i++) {
            int c = i < palette.length ? palette[i] : 0;
            out.write((c >> 16) & 255);
            out.write((c >> 8) & 255);
            out.write(c & 255);
        }
        // loop tanpa henti
        out.write(0x21);
        out.write(0xFF);
        out.write(11);
        writeAscii(out, "NETSCAPE2.0");
        out.write(3);
        out.write(1);
        writeShort(out, 0);
        out.write(0);
        byte[] idx = new byte[w * h];
        int[] child = new int[4096 * 256];
        for (int[] f : frames) {
            for (int i = 0; i < w * h; i++) {
                int c = f[i];
                int r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
                int key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
                short v = cache[key];
                if (v < 0) {
                    v = (short) nearest(palette, (r & 0xF8) | 4, (g & 0xF8) | 4, (b & 0xF8) | 4);
                    cache[key] = v;
                }
                idx[i] = (byte) v;
            }
            out.write(0x21);
            out.write(0xF9);
            out.write(4);
            out.write(0x04); // disposal: tidak dihapus
            writeShort(out, delayCs);
            out.write(0);
            out.write(0);
            out.write(0x2C);
            writeShort(out, 0);
            writeShort(out, 0);
            writeShort(out, w);
            writeShort(out, h);
            out.write(0);
            out.write(8);
            lzw(out, idx, child);
            out.write(0);
        }
        out.write(0x3B);
        return out.toByteArray();
    }

    private static int nearest(int[] pal, int r, int g, int b) {
        int best = 0;
        long bd = Long.MAX_VALUE;
        for (int i = 0; i < pal.length; i++) {
            int c = pal[i];
            int dr = ((c >> 16) & 255) - r, dg = ((c >> 8) & 255) - g, db = (c & 255) - b;
            long d = 3L * dr * dr + 4L * dg * dg + 2L * db * db;
            if (d < bd) {
                bd = d;
                best = i;
            }
        }
        return best;
    }

    // ───────────── Palet (median cut) ─────────────

    private int[] buildPalette() {
        int total = frames.size() * w * h;
        int stride = Math.max(1, total / 60000);
        int[] samples = new int[Math.min(total, 70000)];
        int n = 0, k = 0;
        outer:
        for (int[] f : frames) {
            for (int i = 0; i < f.length; i++) {
                if ((k++ % stride) != 0) continue;
                if (n >= samples.length) break outer;
                samples[n++] = f[i] & 0xFFFFFF;
            }
        }
        samples = java.util.Arrays.copyOf(samples, n);
        ArrayList<int[]> boxes = new ArrayList<>(); // setiap kotak: [start, end)
        boxes.add(new int[]{0, n});
        while (boxes.size() < 256) {
            int bi = -1;
            long bestScore = -1;
            for (int i = 0; i < boxes.size(); i++) {
                int[] b = boxes.get(i);
                if (b[1] - b[0] < 2) continue;
                long score = (long) (b[1] - b[0]) * range(samples, b)[3];
                if (score > bestScore) {
                    bestScore = score;
                    bi = i;
                }
            }
            if (bi < 0) break;
            int[] b = boxes.get(bi);
            int[] rg = range(samples, b);
            int ch = rg[0] >= rg[1] && rg[0] >= rg[2] ? 16 : (rg[1] >= rg[2] ? 8 : 0);
            sortRange(samples, b[0], b[1], ch);
            int mid = (b[0] + b[1]) / 2;
            boxes.set(bi, new int[]{b[0], mid});
            boxes.add(new int[]{mid, b[1]});
        }
        int[] pal = new int[boxes.size()];
        for (int i = 0; i < pal.length; i++) {
            int[] b = boxes.get(i);
            long sr = 0, sg = 0, sb = 0;
            int cnt = Math.max(1, b[1] - b[0]);
            for (int j = b[0]; j < b[1]; j++) {
                sr += (samples[j] >> 16) & 255;
                sg += (samples[j] >> 8) & 255;
                sb += samples[j] & 255;
            }
            pal[i] = (int) (sr / cnt) << 16 | (int) (sg / cnt) << 8 | (int) (sb / cnt);
        }
        if (pal.length == 0) return new int[]{0};
        return pal;
    }

    /** @return {rangeR, rangeG, rangeB, maxRange} */
    private static int[] range(int[] s, int[] b) {
        int minR = 255, maxR = 0, minG = 255, maxG = 0, minB = 255, maxB = 0;
        for (int i = b[0]; i < b[1]; i++) {
            int c = s[i];
            int r = (c >> 16) & 255, g = (c >> 8) & 255, bl = c & 255;
            if (r < minR) minR = r;
            if (r > maxR) maxR = r;
            if (g < minG) minG = g;
            if (g > maxG) maxG = g;
            if (bl < minB) minB = bl;
            if (bl > maxB) maxB = bl;
        }
        int rr = maxR - minR, rg = maxG - minG, rb = maxB - minB;
        return new int[]{rr, rg, rb, Math.max(rr, Math.max(rg, rb))};
    }

    private static void sortRange(int[] s, int from, int to, int shift) {
        long[] tmp = new long[to - from];
        for (int i = from; i < to; i++) tmp[i - from] = ((long) ((s[i] >> shift) & 255) << 32) | (s[i] & 0xFFFFFFFFL);
        java.util.Arrays.sort(tmp);
        for (int i = from; i < to; i++) s[i] = (int) (tmp[i - from] & 0xFFFFFFFFL);
    }

    // ───────────── LZW ─────────────

    private static void lzw(ByteArrayOutputStream out, byte[] data, int[] child) {
        final int clear = 256, eoi = 257;
        BitSink sink = new BitSink(out);
        int codeSize = 9;
        int next = 258;
        java.util.Arrays.fill(child, 0);
        sink.write(clear, codeSize);
        int cur = data[0] & 255;
        for (int i = 1; i < data.length; i++) {
            int b = data[i] & 255;
            int c = child[cur * 256 + b];
            if (c != 0) {
                cur = c;
            } else {
                sink.write(cur, codeSize);
                if (next < 4096) {
                    child[cur * 256 + b] = next++;
                    if (next - 1 == (1 << codeSize) && codeSize < 12) codeSize++;
                } else {
                    sink.write(clear, codeSize);
                    java.util.Arrays.fill(child, 0);
                    next = 258;
                    codeSize = 9;
                }
                cur = b;
            }
        }
        sink.write(cur, codeSize);
        sink.write(eoi, codeSize);
        sink.flush();
    }

    private static final class BitSink {
        private final ByteArrayOutputStream out;
        private final byte[] block = new byte[255];
        private int blockLen = 0;
        private int acc = 0, bits = 0;

        BitSink(ByteArrayOutputStream out) {
            this.out = out;
        }

        void write(int code, int size) {
            acc |= code << bits;
            bits += size;
            while (bits >= 8) {
                put(acc & 255);
                acc >>>= 8;
                bits -= 8;
            }
        }

        private void put(int b) {
            block[blockLen++] = (byte) b;
            if (blockLen == 255) emit();
        }

        private void emit() {
            if (blockLen == 0) return;
            out.write(blockLen);
            out.write(block, 0, blockLen);
            blockLen = 0;
        }

        void flush() {
            if (bits > 0) put(acc & 255);
            acc = 0;
            bits = 0;
            emit();
        }
    }

    private static void writeShort(ByteArrayOutputStream o, int v) {
        o.write(v & 255);
        o.write((v >> 8) & 255);
    }

    private static void writeAscii(ByteArrayOutputStream o, String s) {
        for (int i = 0; i < s.length(); i++) o.write(s.charAt(i));
    }
}
