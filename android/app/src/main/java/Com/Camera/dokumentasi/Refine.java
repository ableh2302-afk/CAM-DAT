package Com.Camera.dokumentasi;

/**
 * Menajamkan seleksi kasar (lingkaran/lasso yang digambar pengguna) menjadi bentuk objek yang pas:
 * warna latar dipelajari dari cincin di sekeliling lasso, lalu piksel di dalam lasso yang warnanya
 * menyimpang dari latar dianggap objek (termasuk bayangannya).
 */
public final class Refine {
    private Refine() {}

    /**
     * @param lasso mask kasar (0/255)
     * @param sens  kepekaan 0..100 (makin tinggi, makin banyak piksel dianggap objek, termasuk bayangan tipis)
     * @return mask objek (0/255), selalu berada di dalam lasso
     */
    public static byte[] objectInLasso(int[] argb, int w, int h, byte[] lasso, int sens) {
        int short_ = Math.min(w, h);
        byte[] inner = Masks.dilate(lasso, w, h, 2);
        byte[] result = new byte[w * h];
        // perkiraan warna latar di dalam lasso: interpolasi halus (Laplace) dari piksel di sekeliling lasso
        float[][] est = estimateBackground(argb, w, h, inner);
        if (est == null) {
            System.arraycopy(lasso, 0, result, 0, w * h);
            return result;
        }
        float f = 1.4f - 0.8f * (sens / 100f);
        float tau = 34f * f;
        byte[] obj = new byte[w * h];
        for (int i = 0; i < w * h; i++) {
            if (lasso[i] == 0) continue;
            int c = argb[i];
            float dr = ((c >> 16) & 255) - est[0][i];
            float dg = ((c >> 8) & 255) - est[1][i];
            float db = (c & 255) - est[2][i];
            if (Math.sqrt(dr * dr + dg * dg + db * db) > tau) obj[i] = (byte) 255;
        }
        obj = removeSmall(obj, w, h, Math.max(12, (short_ / 120) * short_ / 120));
        obj = Masks.dilate(obj, w, h, 1);
        Wand.fillHoles(obj, w, h);
        for (int i = 0; i < w * h; i++) result[i] = (byte) ((obj[i] != 0 && inner[i] != 0) ? 255 : 0);
        return result;
    }

    /** Warna latar yang "seharusnya" ada di dalam area (di resolusi penuh, dari grid kasar). */
    private static float[][] estimateBackground(int[] argb, int w, int h, byte[] area) {
        int scale = Math.max(1, Math.max(w, h) / 360);
        int gw = (w + scale - 1) / scale, gh = (h + scale - 1) / scale;
        float[][] g = new float[3][gw * gh];
        boolean[] unknown = new boolean[gw * gh];
        boolean[] known = new boolean[gw * gh];
        int nUnknown = 0, nKnown = 0;
        for (int gy = 0; gy < gh; gy++) {
            for (int gx = 0; gx < gw; gx++) {
                int sr = 0, sg = 0, sb = 0, n = 0;
                boolean anyArea = false;
                for (int dy = 0; dy < scale; dy++) {
                    int y = gy * scale + dy;
                    if (y >= h) break;
                    for (int dx = 0; dx < scale; dx++) {
                        int x = gx * scale + dx;
                        if (x >= w) break;
                        int i = y * w + x;
                        if (area[i] != 0) {
                            anyArea = true;
                        } else {
                            int c = argb[i];
                            sr += (c >> 16) & 255;
                            sg += (c >> 8) & 255;
                            sb += c & 255;
                            n++;
                        }
                    }
                }
                int gi = gy * gw + gx;
                if (anyArea) {
                    unknown[gi] = true;
                    nUnknown++;
                } else if (n > 0) {
                    known[gi] = true;
                    nKnown++;
                    g[0][gi] = (float) sr / n;
                    g[1][gi] = (float) sg / n;
                    g[2][gi] = (float) sb / n;
                }
            }
        }
        if (nKnown < 20 || nUnknown == 0) return null;
        // isi awal: sebar dari tepi ke dalam
        boolean[] filled = known.clone();
        int remaining = nUnknown, guard = 0;
        while (remaining > 0 && guard++ < gw + gh) {
            java.util.ArrayList<int[]> upd = new java.util.ArrayList<>();
            for (int y = 0; y < gh; y++) {
                for (int x = 0; x < gw; x++) {
                    int i = y * gw + x;
                    if (filled[i]) continue;
                    float r = 0, gg = 0, b = 0;
                    int n = 0;
                    for (int dy = -1; dy <= 1; dy++) {
                        for (int dx = -1; dx <= 1; dx++) {
                            int xx = x + dx, yy = y + dy;
                            if (xx < 0 || yy < 0 || xx >= gw || yy >= gh) continue;
                            int j = yy * gw + xx;
                            if (!filled[j]) continue;
                            r += g[0][j];
                            gg += g[1][j];
                            b += g[2][j];
                            n++;
                        }
                    }
                    if (n > 0) upd.add(new int[]{i, Math.round(r / n * 16), Math.round(gg / n * 16), Math.round(b / n * 16)});
                }
            }
            if (upd.isEmpty()) break;
            for (int[] u : upd) {
                g[0][u[0]] = u[1] / 16f;
                g[1][u[0]] = u[2] / 16f;
                g[2][u[0]] = u[3] / 16f;
                filled[u[0]] = true;
                remaining--;
            }
        }
        // haluskan (Gauss-Seidel) agar mengikuti gradasi latar di sekitar
        for (int it = 0; it < 300; it++) {
            for (int y = 0; y < gh; y++) {
                for (int x = 0; x < gw; x++) {
                    int i = y * gw + x;
                    if (!unknown[i]) continue;
                    for (int c = 0; c < 3; c++) {
                        float s = 0;
                        int n = 0;
                        if (x > 0) { s += g[c][i - 1]; n++; }
                        if (x < gw - 1) { s += g[c][i + 1]; n++; }
                        if (y > 0) { s += g[c][i - gw]; n++; }
                        if (y < gh - 1) { s += g[c][i + gw]; n++; }
                        if (n > 0) g[c][i] = s / n;
                    }
                }
            }
        }
        float[][] out = new float[3][w * h];
        for (int y = 0; y < h; y++) {
            float fy = Math.max(0f, Math.min(gh - 1f, (y + 0.5f) / scale - 0.5f));
            int y0 = (int) fy, y1 = Math.min(gh - 1, y0 + 1);
            float ty = fy - y0;
            for (int x = 0; x < w; x++) {
                float fx = Math.max(0f, Math.min(gw - 1f, (x + 0.5f) / scale - 0.5f));
                int x0 = (int) fx, x1 = Math.min(gw - 1, x0 + 1);
                float tx = fx - x0;
                for (int c = 0; c < 3; c++) {
                    float a = g[c][y0 * gw + x0] * (1 - tx) + g[c][y0 * gw + x1] * tx;
                    float bb = g[c][y1 * gw + x0] * (1 - tx) + g[c][y1 * gw + x1] * tx;
                    out[c][y * w + x] = a * (1 - ty) + bb * ty;
                }
            }
        }
        return out;
    }

    private static float sq(float v) {
        return v * v;
    }

    private static byte[] removeSmall(byte[] m, int w, int h, int minArea) {
        byte[] out = m.clone();
        boolean[] seen = new boolean[w * h];
        int[] q = new int[w * h];
        for (int s = 0; s < w * h; s++) {
            if (m[s] == 0 || seen[s]) continue;
            int head = 0, tail = 0;
            q[tail++] = s;
            seen[s] = true;
            while (head < tail) {
                int p = q[head++];
                int px = p % w, py = p / w;
                for (int k = 0; k < 4; k++) {
                    int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                    int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                    if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                    int n = ny * w + nx;
                    if (m[n] != 0 && !seen[n]) {
                        seen[n] = true;
                        q[tail++] = n;
                    }
                }
            }
            if (tail < minArea) for (int i = 0; i < tail; i++) out[q[i]] = 0;
        }
        return out;
    }
}
