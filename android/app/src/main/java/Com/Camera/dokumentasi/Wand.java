package Com.Camera.dokumentasi;

/** Seleksi "tongkat ajaib": area bersambung yang warnanya mirip dengan titik yang diketuk. */
public final class Wand {
    private Wand() {}

    /**
     * @param tol toleransi jarak warna RGB (0..255), umumnya 10..90
     * @return mask (0 / 255) berukuran w*h
     */
    public static byte[] grow(int[] argb, int w, int h, int sx, int sy, int tol, boolean fillHoles) {
        byte[] mask = new byte[w * h];
        if (sx < 0 || sy < 0 || sx >= w || sy >= h) return mask;
        // haluskan 3x3 agar noise tidak memutus area
        int[] r = new int[w * h], g = new int[w * h], b = new int[w * h];
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int sr = 0, sg = 0, sb = 0, n = 0;
                for (int dy = -1; dy <= 1; dy++) {
                    int yy = y + dy;
                    if (yy < 0 || yy >= h) continue;
                    for (int dx = -1; dx <= 1; dx++) {
                        int xx = x + dx;
                        if (xx < 0 || xx >= w) continue;
                        int c = argb[yy * w + xx];
                        sr += (c >> 16) & 255;
                        sg += (c >> 8) & 255;
                        sb += c & 255;
                        n++;
                    }
                }
                int i = y * w + x;
                r[i] = sr / n;
                g[i] = sg / n;
                b[i] = sb / n;
            }
        }
        // warna acuan = rata-rata 5x5 di sekitar titik
        int ar = 0, ag = 0, ab = 0, an = 0;
        for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
                int xx = sx + dx, yy = sy + dy;
                if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                int i = yy * w + xx;
                ar += r[i];
                ag += g[i];
                ab += b[i];
                an++;
            }
        }
        ar /= an;
        ag /= an;
        ab /= an;
        long tol2 = (long) tol * tol;
        long st = (long) (tol * 0.35);
        long step2 = st * st;
        long far2 = (long) (tol * 2) * (long) (tol * 2);

        int[] queue = new int[w * h];
        int head = 0, tail = 0;
        int s0 = sy * w + sx;
        mask[s0] = (byte) 255;
        queue[tail++] = s0;
        while (head < tail) {
            int p = queue[head++];
            int px = p % w, py = p / w;
            for (int k = 0; k < 4; k++) {
                int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                int q = ny * w + nx;
                if (mask[q] != 0) continue;
                long d0 = sq(r[q] - ar) + sq(g[q] - ag) + sq(b[q] - ab);
                boolean ok = d0 <= tol2;
                if (!ok && d0 <= far2) {
                    long ds = sq(r[q] - r[p]) + sq(g[q] - g[p]) + sq(b[q] - b[p]);
                    ok = ds <= step2; // mengikuti perubahan warna yang pelan (bayangan / gradasi)
                }
                if (ok) {
                    mask[q] = (byte) 255;
                    queue[tail++] = q;
                }
            }
        }
        if (fillHoles) fillHoles(mask, w, h);
        return mask;
    }

    private static long sq(int v) {
        return (long) v * v;
    }

    /** Menutup lubang kecil di dalam seleksi (mis. mata, logo di baju). */
    public static void fillHoles(byte[] mask, int w, int h) {
        boolean[] outside = new boolean[w * h];
        int[] queue = new int[w * h];
        int head = 0, tail = 0;
        for (int x = 0; x < w; x++) {
            for (int y : new int[]{0, h - 1}) {
                int i = y * w + x;
                if (mask[i] == 0 && !outside[i]) {
                    outside[i] = true;
                    queue[tail++] = i;
                }
            }
        }
        for (int y = 0; y < h; y++) {
            for (int x : new int[]{0, w - 1}) {
                int i = y * w + x;
                if (mask[i] == 0 && !outside[i]) {
                    outside[i] = true;
                    queue[tail++] = i;
                }
            }
        }
        while (head < tail) {
            int p = queue[head++];
            int px = p % w, py = p / w;
            for (int k = 0; k < 4; k++) {
                int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                int q = ny * w + nx;
                if (mask[q] == 0 && !outside[q]) {
                    outside[q] = true;
                    queue[tail++] = q;
                }
            }
        }
        for (int i = 0; i < w * h; i++) if (mask[i] == 0 && !outside[i]) mask[i] = (byte) 255;
    }
}
