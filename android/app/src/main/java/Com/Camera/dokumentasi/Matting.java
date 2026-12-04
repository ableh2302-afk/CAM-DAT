package Com.Camera.dokumentasi;

/**
 * Pemotong latar: warna latar dipelajari dari tepi foto, lalu objek dipisahkan dengan "random walker"
 * (segmentasi yang mengikuti tepi gambar). Hasil berupa alpha lembut (0..255).
 * Hasil AI (bila ada) hanya dipakai sebagai petunjuk objek, bukan batas akhir.
 */
public final class Matting {
    private Matting() {}

    /**
     * @param aiFg  keyakinan objek dari AI (0..255) atau null
     * @param extraBg area yang pasti latar (0/255, mis. hasil ketukan pengguna) atau null
     * @param tol   toleransi warna latar 10..90 (bawaan 40)
     */
    public static byte[] cutout(int[] argb, int w, int h, byte[] aiFg, byte[] extraBg, int tol) {
        int n = w * h;
        int[] sm = smooth(argb, w, h);
        float[][] mean = new float[4][3];
        float[] tau = new float[4];
        int nClusters = borderClusters(sm, w, h, mean, tau, tol / 40f);
        byte[] alpha = new byte[n];
        if (nClusters == 0) {
            java.util.Arrays.fill(alpha, (byte) 255);
            return alpha;
        }
        // seberapa mirip dengan warna latar (<=1 : mirip latar)
        float[] rel = new float[n];
        for (int i = 0; i < n; i++) {
            int c = sm[i];
            float r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
            float best = Float.MAX_VALUE;
            for (int k = 0; k < nClusters; k++) {
                float d = (float) Math.sqrt(sq(r - mean[k][0]) + sq(g - mean[k][1]) + sq(b - mean[k][2])) / tau[k];
                if (d < best) best = d;
            }
            rel[i] = best;
        }
        // ---- biji (seed) ----
        // 0 = belum diketahui, 1 = latar, 2 = objek
        byte[] seed = new byte[n];
        int[] queue = new int[n];
        int head = 0, tail = 0;
        int band = Math.max(2, Math.min(w, h) / 150);
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                if (x >= band && y >= band && x < w - band && y < h - band) continue;
                int i = y * w + x;
                if (rel[i] <= 1f && seed[i] == 0) {
                    seed[i] = 1;
                    queue[tail++] = i;
                }
            }
        }
        while (head < tail) { // latar yang bersambung dengan tepi foto
            int p = queue[head++];
            int px = p % w, py = p / w;
            for (int k = 0; k < 4; k++) {
                int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                int q = ny * w + nx;
                if (seed[q] == 0 && rel[q] <= 1f) {
                    seed[q] = 1;
                    queue[tail++] = q;
                }
            }
        }
        // kantong latar yang tidak bersambung ke tepi (mis. celah antara lengan dan badan), bila cukup luas
        int minPocket = Math.max(300, n / 400);
        boolean[] seenPocket = new boolean[n];
        for (int s0 = 0; s0 < n; s0++) {
            if (seed[s0] != 0 || rel[s0] > 1f || seenPocket[s0]) continue;
            int hd = 0, tl = 0;
            queue[tl++] = s0;
            seenPocket[s0] = true;
            while (hd < tl) {
                int p = queue[hd++];
                int px = p % w, py = p / w;
                for (int k = 0; k < 4; k++) {
                    int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                    int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                    if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                    int q = ny * w + nx;
                    if (seed[q] == 0 && rel[q] <= 1f && !seenPocket[q]) {
                        seenPocket[q] = true;
                        queue[tl++] = q;
                    }
                }
            }
            if (tl >= minPocket) for (int i = 0; i < tl; i++) seed[queue[i]] = 1;
        }
        if (extraBg != null) for (int i = 0; i < n; i++) if (extraBg[i] != 0) seed[i] = 1;
        // objek pasti: warnanya jauh berbeda dari latar
        int nFg = 0;
        for (int i = 0; i < n; i++) {
            if (seed[i] == 0 && rel[i] > 3f) {
                seed[i] = 2;
                nFg++;
            }
        }
        if (aiFg != null) { // petunjuk AI hanya dipercaya bila warnanya memang beda dari latar
            for (int i = 0; i < n; i++) {
                if ((aiFg[i] & 255) > 230 && rel[i] > 1.4f && seed[i] != 1) {
                    if (seed[i] != 2) nFg++;
                    seed[i] = 2;
                }
            }
        }
        if (nFg < Math.max(20, n / 2000)) { // belum ada objek pasti: pakai yang paling berbeda
            for (int i = 0; i < n; i++) {
                if (seed[i] == 0 && rel[i] > 1.6f) {
                    seed[i] = 2;
                    nFg++;
                }
            }
        }
        if (nFg == 0) {
            java.util.Arrays.fill(alpha, (byte) 0);
            return alpha;
        }
        float[] p = randomWalker(sm, w, h, seed);
        for (int i = 0; i < n; i++) {
            float v = (p[i] - 0.3f) / 0.4f;
            v = v < 0 ? 0 : (v > 1 ? 1 : v);
            v = v * v * (3 - 2 * v);
            alpha[i] = (byte) Math.round(v * 255);
        }
        return alpha;
    }

    // ───────────── Random walker ─────────────

    private static float[] randomWalker(int[] img, int w, int h, byte[] seed) {
        // tingkat kasar dulu (1/4), lalu halus
        int f = 4;
        int cw = Math.max(1, w / f), ch = Math.max(1, h / f);
        int[] cimg = new int[cw * ch];
        byte[] cseed = new byte[cw * ch];
        for (int y = 0; y < ch; y++) {
            for (int x = 0; x < cw; x++) {
                int sr = 0, sg = 0, sb = 0, nn = 0, s1 = 0, s2 = 0;
                for (int dy = 0; dy < f; dy++) {
                    for (int dx = 0; dx < f; dx++) {
                        int xx = Math.min(w - 1, x * f + dx), yy = Math.min(h - 1, y * f + dy);
                        int i = yy * w + xx;
                        int c = img[i];
                        sr += (c >> 16) & 255;
                        sg += (c >> 8) & 255;
                        sb += c & 255;
                        nn++;
                        if (seed[i] == 1) s1++;
                        else if (seed[i] == 2) s2++;
                    }
                }
                int ci = y * cw + x;
                cimg[ci] = ((sr / nn) << 16) | ((sg / nn) << 8) | (sb / nn);
                cseed[ci] = (byte) (s1 > nn / 2 ? 1 : (s2 > nn / 2 ? 2 : 0));
            }
        }
        float[] pc = new float[cw * ch];
        for (int i = 0; i < pc.length; i++) pc[i] = cseed[i] == 2 ? 1f : (cseed[i] == 1 ? 0f : 0.5f);
        solve(cimg, cw, ch, cseed, pc, 450);
        float[] p = new float[w * h];
        for (int y = 0; y < h; y++) {
            float fy = Math.max(0f, Math.min(ch - 1f, (y + 0.5f) / f - 0.5f));
            int y0 = (int) fy, y1 = Math.min(ch - 1, y0 + 1);
            float ty = fy - y0;
            for (int x = 0; x < w; x++) {
                int i = y * w + x;
                if (seed[i] == 1) {
                    p[i] = 0f;
                } else if (seed[i] == 2) {
                    p[i] = 1f;
                } else {
                    float fx = Math.max(0f, Math.min(cw - 1f, (x + 0.5f) / f - 0.5f));
                    int x0 = (int) fx, x1 = Math.min(cw - 1, x0 + 1);
                    float tx = fx - x0;
                    float a = pc[y0 * cw + x0] * (1 - tx) + pc[y0 * cw + x1] * tx;
                    float b = pc[y1 * cw + x0] * (1 - tx) + pc[y1 * cw + x1] * tx;
                    p[i] = a * (1 - ty) + b * ty;
                }
            }
        }
        solve(img, w, h, seed, p, 90);
        return p;
    }

    /** Gauss-Seidel/SOR untuk persamaan Laplace berbobot warna; seed tetap. */
    private static void solve(int[] img, int w, int h, byte[] seed, float[] p, int iters) {
        int n = w * h;
        float[] wr = new float[n]; // bobot ke kanan
        float[] wd = new float[n]; // bobot ke bawah
        double sum = 0;
        long cnt = 0;
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int i = y * w + x;
                if (x + 1 < w) {
                    sum += cd(img[i], img[i + 1]);
                    cnt++;
                }
                if (y + 1 < h) {
                    sum += cd(img[i], img[i + w]);
                    cnt++;
                }
            }
        }
        double mean = cnt > 0 ? sum / cnt : 1;
        double beta = 1.0 / (2.0 * Math.max(mean, 4.0)) * 6.0; // tepi tegas menahan penyebaran
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int i = y * w + x;
                if (x + 1 < w) wr[i] = (float) (Math.exp(-beta * cd(img[i], img[i + 1])) + 1e-5);
                if (y + 1 < h) wd[i] = (float) (Math.exp(-beta * cd(img[i], img[i + w])) + 1e-5);
            }
        }
        final float omega = 1.7f;
        for (int it = 0; it < iters; it++) {
            for (int y = 0; y < h; y++) {
                for (int x = 0; x < w; x++) {
                    int i = y * w + x;
                    if (seed[i] != 0) continue;
                    float s = 0, ws = 0;
                    if (x > 0) { float q = wr[i - 1]; s += q * p[i - 1]; ws += q; }
                    if (x + 1 < w) { float q = wr[i]; s += q * p[i + 1]; ws += q; }
                    if (y > 0) { float q = wd[i - w]; s += q * p[i - w]; ws += q; }
                    if (y + 1 < h) { float q = wd[i]; s += q * p[i + w]; ws += q; }
                    if (ws > 0) p[i] += omega * (s / ws - p[i]);
                    if (p[i] < 0) p[i] = 0;
                    else if (p[i] > 1) p[i] = 1;
                }
            }
        }
    }

    /** Jarak warna kuadrat. */
    private static double cd(int a, int b) {
        int dr = ((a >> 16) & 255) - ((b >> 16) & 255);
        int dg = ((a >> 8) & 255) - ((b >> 8) & 255);
        int db = (a & 255) - (b & 255);
        return dr * dr + dg * dg + db * db;
    }

    // ───────────── Warna latar dari tepi foto ─────────────

    private static int borderClusters(int[] img, int w, int h, float[][] mean, float[] tau, float tolScale) {
        int band = Math.max(3, Math.min(w, h) / 60);
        int total = 0;
        int[] border = new int[w * h];
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                if (x < band || y < band || x >= w - band || y >= h - band) border[total++] = img[y * w + x];
            }
        }
        if (total < 50) return 0;
        int step = Math.max(1, total / 5000);
        int ns = 0;
        float[][] s = new float[Math.min(total, 5001)][];
        for (int i = 0; i < total && ns < s.length; i += step) {
            int c = border[i];
            s[ns++] = new float[]{(c >> 16) & 255, (c >> 8) & 255, c & 255};
        }
        int K = Math.min(4, Math.max(1, ns / 50));
        float[][] m = new float[K][3];
        for (int k = 0; k < K; k++) m[k] = s[(k * ns) / K].clone();
        int[] as = new int[ns];
        for (int it = 0; it < 12; it++) {
            for (int i = 0; i < ns; i++) {
                int best = 0;
                float bd = Float.MAX_VALUE;
                for (int k = 0; k < K; k++) {
                    float d = sq(s[i][0] - m[k][0]) + sq(s[i][1] - m[k][1]) + sq(s[i][2] - m[k][2]);
                    if (d < bd) {
                        bd = d;
                        best = k;
                    }
                }
                as[i] = best;
            }
            float[][] sum = new float[K][3];
            int[] cnt = new int[K];
            for (int i = 0; i < ns; i++) {
                for (int c = 0; c < 3; c++) sum[as[i]][c] += s[i][c];
                cnt[as[i]]++;
            }
            for (int k = 0; k < K; k++) if (cnt[k] > 0) for (int c = 0; c < 3; c++) m[k][c] = sum[k][c] / cnt[k];
        }
        float[][] sd = new float[K][3];
        int[] cnt = new int[K];
        for (int i = 0; i < ns; i++) {
            for (int c = 0; c < 3; c++) sd[as[i]][c] += sq(s[i][c] - m[as[i]][c]);
            cnt[as[i]]++;
        }
        int used = 0;
        for (int k = 0; k < K; k++) {
            if (cnt[k] < ns * 0.10) continue; // hanya warna yang dominan di tepi = latar
            float avg = (float) Math.sqrt((sd[k][0] + sd[k][1] + sd[k][2]) / (3f * cnt[k]));
            mean[used] = m[k];
            tau[used] = Math.max(14f, Math.min(42f, 2.2f * avg)) * tolScale;
            used++;
        }
        return used;
    }

    private static int[] smooth(int[] a, int w, int h) {
        int[] o = new int[w * h];
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int sr = 0, sg = 0, sb = 0, n = 0;
                for (int dy = -1; dy <= 1; dy++) {
                    int yy = y + dy;
                    if (yy < 0 || yy >= h) continue;
                    for (int dx = -1; dx <= 1; dx++) {
                        int xx = x + dx;
                        if (xx < 0 || xx >= w) continue;
                        int c = a[yy * w + xx];
                        sr += (c >> 16) & 255;
                        sg += (c >> 8) & 255;
                        sb += c & 255;
                        n++;
                    }
                }
                o[y * w + x] = ((sr / n) << 16) | ((sg / n) << 8) | (sb / n);
            }
        }
        return o;
    }

    private static float sq(float v) {
        return v * v;
    }
}
