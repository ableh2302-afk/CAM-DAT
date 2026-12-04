package Com.Camera.dokumentasi;

/**
 * Menghapus objek dengan mengisi area kosong memakai tekstur dari bagian foto yang lain
 * (PatchMatch bertingkat + voting, seperti "content-aware fill"). Tidak memakai blur.
 * Murni Java tanpa dependensi Android.
 */
public final class Inpainter {
    public interface Progress {
        void onProgress(int percent);
    }

    private static final int R = 3; // radius patch: 7x7
    private static final int KNOWN_W = 16;

    private static final class Level {
        int w, h;
        int[] img;      // 0xRRGGBB
        boolean[] hole; // area yang harus diisi
        int[] sat;      // summed-area table jumlah hole
        int[] nx, ny;   // nearest-neighbour field (pusat patch sumber) untuk setiap pusat patch target
        boolean[] isTarget;
        int[] targets;  // indeks pusat target, urutan baris
        int[] valid;    // semua pusat sumber yang valid
        int nValid;
    }

    private long seed = 88172645463325252L;

    private int rnd(int n) {
        seed ^= seed << 13;
        seed ^= seed >>> 7;
        seed ^= seed << 17;
        long v = (seed >>> 1) % n;
        return (int) v;
    }

    /** @return piksel hasil (alpha 255), atau null bila tidak ada cukup area sumber. */
    public static int[] inpaint(int[] argb, int w, int h, boolean[] hole, Progress progress) {
        return new Inpainter().run(argb, w, h, hole, progress);
    }

    private int[] run(int[] argb, int w, int h, boolean[] hole, Progress progress) {
        int holeCount = 0;
        int x0 = w, y0 = h, x1 = -1, y1 = -1;
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                if (hole[y * w + x]) {
                    holeCount++;
                    if (x < x0) x0 = x;
                    if (x > x1) x1 = x;
                    if (y < y0) y0 = y;
                    if (y > y1) y1 = y;
                }
            }
        }
        int[] out = new int[w * h];
        for (int i = 0; i < out.length; i++) out[i] = 0xFF000000 | (argb[i] & 0xFFFFFF);
        if (holeCount == 0) return out;
        if (holeCount > w * h * 0.85) return null;

        // Piramida
        java.util.ArrayList<Level> levels = new java.util.ArrayList<>();
        Level base = new Level();
        base.w = w;
        base.h = h;
        base.img = new int[w * h];
        for (int i = 0; i < w * h; i++) base.img[i] = argb[i] & 0xFFFFFF;
        base.hole = hole.clone();
        levels.add(base);
        int bw = x1 - x0 + 1, bh = y1 - y0 + 1;
        while (true) {
            Level cur = levels.get(levels.size() - 1);
            int holeMax = Math.max(bw, bh);
            if (holeMax <= 28 || Math.min(cur.w, cur.h) < 56 || levels.size() >= 9) break;
            levels.add(downsample(cur));
            bw = (bw + 1) / 2;
            bh = (bh + 1) / 2;
        }
        for (Level lv : levels) prepare(lv);
        Level top = levels.get(levels.size() - 1);
        if (top.nValid < 30) return null;

        int total = levels.size();
        for (int li = total - 1; li >= 0; li--) {
            Level lv = levels.get(li);
            if (progress != null) progress.onProgress((int) (100.0 * (total - 1 - li) / total));
            int emIters;
            int pmIters;
            if (li == total - 1) {
                diffuseFill(lv);
                initRandomNnf(lv);
                emIters = 6;
                pmIters = 6;
            } else {
                Level coarse = levels.get(li + 1);
                initFromCoarse(coarse, lv);
                upsampleNnf(coarse, lv);
                vote(lv);
                boolean big = lv.targets.length > 250000;
                emIters = li == 0 ? (big ? 1 : 2) : 3;
                pmIters = li == 0 ? (big ? 2 : 3) : 4;
            }
            for (int it = 0; it < emIters; it++) {
                patchMatch(lv, pmIters);
                vote(lv);
            }
        }
        Level l0 = levels.get(0);
        for (int i = 0; i < w * h; i++) {
            if (hole[i]) out[i] = 0xFF000000 | l0.img[i];
        }
        if (progress != null) progress.onProgress(100);
        return out;
    }

    // ───────────── Piramida ─────────────

    private Level downsample(Level s) {
        Level d = new Level();
        d.w = Math.max(1, s.w / 2);
        d.h = Math.max(1, s.h / 2);
        d.img = new int[d.w * d.h];
        d.hole = new boolean[d.w * d.h];
        for (int y = 0; y < d.h; y++) {
            for (int x = 0; x < d.w; x++) {
                int sr = 0, sg = 0, sb = 0, n = 0;
                boolean anyHole = false;
                int sr2 = 0, sg2 = 0, sb2 = 0, n2 = 0;
                for (int dy = 0; dy < 2; dy++) {
                    for (int dx = 0; dx < 2; dx++) {
                        int xx = Math.min(s.w - 1, 2 * x + dx);
                        int yy = Math.min(s.h - 1, 2 * y + dy);
                        int i = yy * s.w + xx;
                        int c = s.img[i];
                        if (s.hole[i]) {
                            anyHole = true;
                        } else {
                            sr += (c >> 16) & 255;
                            sg += (c >> 8) & 255;
                            sb += c & 255;
                            n++;
                        }
                        sr2 += (c >> 16) & 255;
                        sg2 += (c >> 8) & 255;
                        sb2 += c & 255;
                        n2++;
                    }
                }
                int i = y * d.w + x;
                d.hole[i] = anyHole;
                if (n > 0) d.img[i] = ((sr / n) << 16) | ((sg / n) << 8) | (sb / n);
                else d.img[i] = ((sr2 / n2) << 16) | ((sg2 / n2) << 8) | (sb2 / n2);
            }
        }
        return d;
    }

    private void prepare(Level lv) {
        int w = lv.w, h = lv.h;
        lv.sat = new int[(w + 1) * (h + 1)];
        for (int y = 0; y < h; y++) {
            int row = 0;
            for (int x = 0; x < w; x++) {
                row += lv.hole[y * w + x] ? 1 : 0;
                lv.sat[(y + 1) * (w + 1) + (x + 1)] = lv.sat[y * (w + 1) + (x + 1)] + row;
            }
        }
        lv.nx = new int[w * h];
        lv.ny = new int[w * h];
        lv.isTarget = new boolean[w * h];
        int nT = 0;
        int[] tmp = new int[w * h];
        int nv = 0;
        int[] vtmp = new int[w * h];
        for (int y = R; y < h - R; y++) {
            for (int x = R; x < w - R; x++) {
                int c = holeIn(lv, x, y);
                if (c > 0) {
                    lv.isTarget[y * w + x] = true;
                    tmp[nT++] = y * w + x;
                } else {
                    vtmp[nv++] = y * w + x;
                }
            }
        }
        lv.targets = java.util.Arrays.copyOf(tmp, nT);
        lv.valid = java.util.Arrays.copyOf(vtmp, nv);
        lv.nValid = nv;
    }

    private static int holeIn(Level lv, int cx, int cy) {
        int w1 = lv.w + 1;
        int x0 = cx - R, y0 = cy - R, x1 = cx + R + 1, y1 = cy + R + 1;
        return lv.sat[y1 * w1 + x1] - lv.sat[y0 * w1 + x1] - lv.sat[y1 * w1 + x0] + lv.sat[y0 * w1 + x0];
    }

    private boolean validSource(Level lv, int cx, int cy) {
        if (cx < R || cy < R || cx >= lv.w - R || cy >= lv.h - R) return false;
        return holeIn(lv, cx, cy) == 0;
    }

    /** Buang isi asli area kosong (mis. objek yang dihapus) dan ganti dengan hasil tingkat yang lebih kasar. */
    private void initFromCoarse(Level coarse, Level lv) {
        int w = lv.w, h = lv.h;
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int i = y * w + x;
                if (!lv.hole[i]) continue;
                int cx = Math.min(coarse.w - 1, x / 2);
                int cy = Math.min(coarse.h - 1, y / 2);
                lv.img[i] = coarse.img[cy * coarse.w + cx];
            }
        }
    }

    // ───────────── Inisialisasi ─────────────

    /** Isi awal di tingkat paling kasar: rata-rata tetangga dari tepi ke tengah. */
    private void diffuseFill(Level lv) {
        int w = lv.w, h = lv.h;
        boolean[] filled = new boolean[w * h];
        for (int i = 0; i < w * h; i++) filled[i] = !lv.hole[i];
        int remaining = 0;
        for (int i = 0; i < w * h; i++) if (!filled[i]) remaining++;
        int guard = 0;
        while (remaining > 0 && guard++ < w + h + 10) {
            java.util.ArrayList<int[]> upd = new java.util.ArrayList<>();
            for (int y = 0; y < h; y++) {
                for (int x = 0; x < w; x++) {
                    int i = y * w + x;
                    if (filled[i]) continue;
                    int sr = 0, sg = 0, sb = 0, n = 0;
                    for (int dy = -1; dy <= 1; dy++) {
                        for (int dx = -1; dx <= 1; dx++) {
                            int xx = x + dx, yy = y + dy;
                            if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
                            int j = yy * w + xx;
                            if (!filled[j]) continue;
                            int c = lv.img[j];
                            sr += (c >> 16) & 255;
                            sg += (c >> 8) & 255;
                            sb += c & 255;
                            n++;
                        }
                    }
                    if (n > 0) upd.add(new int[]{i, ((sr / n) << 16) | ((sg / n) << 8) | (sb / n)});
                }
            }
            if (upd.isEmpty()) break;
            for (int[] u : upd) {
                lv.img[u[0]] = u[1];
                filled[u[0]] = true;
                remaining--;
            }
        }
    }

    private void initRandomNnf(Level lv) {
        for (int t : lv.targets) {
            int q = lv.valid[rnd(lv.nValid)];
            lv.nx[t] = q % lv.w;
            lv.ny[t] = q / lv.w;
        }
    }

    private void upsampleNnf(Level coarse, Level lv) {
        int w = lv.w, h = lv.h;
        for (int t : lv.targets) {
            int x = t % w, y = t / w;
            int cx = Math.min(coarse.w - 1, x / 2);
            int cy = Math.min(coarse.h - 1, y / 2);
            int ci = cy * coarse.w + cx;
            int qx, qy;
            if (coarse.isTarget[ci]) {
                qx = coarse.nx[ci] * 2 + (x & 1);
                qy = coarse.ny[ci] * 2 + (y & 1);
            } else {
                qx = -1;
                qy = -1;
            }
            if (qx < 0 || !validSource(lv, qx, qy)) {
                // cari sumber valid terdekat dari tebakan, atau acak
                int found = -1;
                if (qx >= 0) {
                    for (int rad = 1; rad <= 6 && found < 0; rad++) {
                        for (int dy = -rad; dy <= rad && found < 0; dy++) {
                            for (int dx = -rad; dx <= rad; dx++) {
                                if (validSource(lv, qx + dx, qy + dy)) {
                                    found = (qy + dy) * w + (qx + dx);
                                    break;
                                }
                            }
                        }
                    }
                }
                if (found < 0) found = lv.valid[rnd(lv.nValid)];
                qx = found % w;
                qy = found / w;
            }
            lv.nx[t] = qx;
            lv.ny[t] = qy;
        }
    }

    // ───────────── PatchMatch ─────────────

    /** SSD antar patch; piksel yang benar-benar diketahui (bukan area kosong) berbobot jauh lebih besar. */
    private static int dist(Level lv, int tx, int ty, int sx, int sy, int limit) {
        int w = lv.w;
        int[] img = lv.img;
        boolean[] hole = lv.hole;
        int sum = 0;
        for (int dy = -R; dy <= R; dy++) {
            int ti = (ty + dy) * w + tx - R;
            int si = (sy + dy) * w + sx - R;
            for (int dx = -R; dx <= R; dx++, ti++, si++) {
                int a = img[ti], b = img[si];
                int dr = ((a >> 16) & 255) - ((b >> 16) & 255);
                int dg = ((a >> 8) & 255) - ((b >> 8) & 255);
                int db = (a & 255) - (b & 255);
                int d2 = dr * dr + dg * dg + db * db;
                sum += hole[ti] ? d2 : d2 * KNOWN_W;
            }
            if (sum >= limit) return sum;
        }
        return sum;
    }

    private void patchMatch(Level lv, int iters) {
        int w = lv.w, h = lv.h;
        int[] targets = lv.targets;
        int n = targets.length;
        int[] cost = new int[w * h];
        for (int t : targets) cost[t] = dist(lv, t % w, t / w, lv.nx[t], lv.ny[t], Integer.MAX_VALUE);
        int maxR = Math.max(w, h);
        for (int it = 0; it < iters; it++) {
            boolean fwd = (it & 1) == 0;
            int step = fwd ? 1 : -1;
            for (int k = 0; k < n; k++) {
                int t = targets[fwd ? k : n - 1 - k];
                int x = t % w, y = t / w;
                int bx = lv.nx[t], by = lv.ny[t];
                int bd = cost[t];
                // propagasi
                int ox = x - step;
                if (ox >= 0 && ox < w) {
                    int ni = y * w + ox;
                    if (lv.isTarget[ni]) {
                        int cx = lv.nx[ni] + step, cy = lv.ny[ni];
                        if (validSource(lv, cx, cy)) {
                            int d = dist(lv, x, y, cx, cy, bd);
                            if (d < bd) {
                                bd = d;
                                bx = cx;
                                by = cy;
                            }
                        }
                    }
                }
                int oy = y - step;
                if (oy >= 0 && oy < h) {
                    int ni = oy * w + x;
                    if (lv.isTarget[ni]) {
                        int cx = lv.nx[ni], cy = lv.ny[ni] + step;
                        if (validSource(lv, cx, cy)) {
                            int d = dist(lv, x, y, cx, cy, bd);
                            if (d < bd) {
                                bd = d;
                                bx = cx;
                                by = cy;
                            }
                        }
                    }
                }
                // pencarian acak
                int ax = bx, ay = by;
                for (int rad = maxR; rad >= 1; rad >>= 1) {
                    int cx = ax + rnd(2 * rad + 1) - rad;
                    int cy = ay + rnd(2 * rad + 1) - rad;
                    if (!validSource(lv, cx, cy)) continue;
                    int d = dist(lv, x, y, cx, cy, bd);
                    if (d < bd) {
                        bd = d;
                        bx = cx;
                        by = cy;
                    }
                }
                lv.nx[t] = bx;
                lv.ny[t] = by;
                cost[t] = bd;
            }
        }
    }

    // ───────────── Voting ─────────────

    private void vote(Level lv) {
        int w = lv.w, h = lv.h;
        int n = lv.targets.length;
        // Bobot berdasar kemiripan patch: patch yang cocok lebih berpengaruh (hasil tajam, tidak berbaur)
        int[] d = new int[n];
        for (int k = 0; k < n; k++) {
            int t = lv.targets[k];
            d[k] = dist(lv, t % w, t / w, lv.nx[t], lv.ny[t], Integer.MAX_VALUE);
        }
        int[] sorted = d.clone();
        java.util.Arrays.sort(sorted);
        double sigma2 = Math.max(1.0, sorted[(int) Math.min(n - 1, n * 0.25)]);
        sigma2 = Math.max(sigma2, (2 * R + 1) * (2 * R + 1) * 3 * 4.0 * KNOWN_W);
        float[] sr = new float[w * h];
        float[] sg = new float[w * h];
        float[] sb = new float[w * h];
        float[] sw = new float[w * h];
        for (int k = 0; k < n; k++) {
            int t = lv.targets[k];
            float wt = (float) Math.max(1e-5, Math.exp(-d[k] / (2.0 * sigma2)));
            int cx = t % w, cy = t / w;
            int qx = lv.nx[t], qy = lv.ny[t];
            for (int dy = -R; dy <= R; dy++) {
                for (int dx = -R; dx <= R; dx++) {
                    int pi = (cy + dy) * w + (cx + dx);
                    if (!lv.hole[pi]) continue;
                    int c = lv.img[(qy + dy) * w + (qx + dx)];
                    sr[pi] += wt * ((c >> 16) & 255);
                    sg[pi] += wt * ((c >> 8) & 255);
                    sb[pi] += wt * (c & 255);
                    sw[pi] += wt;
                }
            }
        }
        for (int i = 0; i < w * h; i++) {
            if (lv.hole[i] && sw[i] > 1e-9f) {
                int r = Math.round(sr[i] / sw[i]);
                int g = Math.round(sg[i] / sw[i]);
                int b = Math.round(sb[i] / sw[i]);
                lv.img[i] = (r << 16) | (g << 8) | b;
            }
        }
    }
}
