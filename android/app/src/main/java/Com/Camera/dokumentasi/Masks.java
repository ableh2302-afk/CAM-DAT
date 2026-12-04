package Com.Camera.dokumentasi;

/** Operasi sederhana pada mask 8-bit. */
public final class Masks {
    private Masks() {}

    /** Perbesar area mask sebanyak radius piksel (kotak). */
    public static byte[] dilate(byte[] m, int w, int h, int radius) {
        if (radius <= 0) return m.clone();
        byte[] tmp = new byte[w * h];
        byte[] out = new byte[w * h];
        for (int y = 0; y < h; y++) {
            // sapuan kiri->kanan: jarak ke piksel aktif terakhir
            int dist = Integer.MAX_VALUE / 2;
            for (int x = 0; x < w; x++) {
                if (m[y * w + x] != 0) dist = 0;
                else if (dist < Integer.MAX_VALUE / 2) dist++;
                if (dist <= radius) tmp[y * w + x] = (byte) 255;
            }
            dist = Integer.MAX_VALUE / 2;
            for (int x = w - 1; x >= 0; x--) {
                if (m[y * w + x] != 0) dist = 0;
                else if (dist < Integer.MAX_VALUE / 2) dist++;
                if (dist <= radius) tmp[y * w + x] = (byte) 255;
            }
        }
        for (int x = 0; x < w; x++) {
            int dist = Integer.MAX_VALUE / 2;
            for (int y = 0; y < h; y++) {
                if (tmp[y * w + x] != 0) dist = 0;
                else if (dist < Integer.MAX_VALUE / 2) dist++;
                if (dist <= radius) out[y * w + x] = (byte) 255;
            }
            dist = Integer.MAX_VALUE / 2;
            for (int y = h - 1; y >= 0; y--) {
                if (tmp[y * w + x] != 0) dist = 0;
                else if (dist < Integer.MAX_VALUE / 2) dist++;
                if (dist <= radius) out[y * w + x] = (byte) 255;
            }
        }
        return out;
    }

    /** Ubah ukuran mask (bilinear) lalu ambang 50%. */
    public static boolean[] resizeToBool(byte[] m, int mw, int mh, int w, int h) {
        boolean[] out = new boolean[w * h];
        for (int y = 0; y < h; y++) {
            float fy = (y + 0.5f) * mh / h - 0.5f;
            int y0 = (int) Math.floor(fy);
            float ty = fy - y0;
            int y1 = Math.min(mh - 1, y0 + 1);
            y0 = Math.max(0, y0);
            for (int x = 0; x < w; x++) {
                float fx = (x + 0.5f) * mw / w - 0.5f;
                int x0 = (int) Math.floor(fx);
                float tx = fx - x0;
                int x1 = Math.min(mw - 1, x0 + 1);
                x0 = Math.max(0, x0);
                float a = (m[y0 * mw + x0] & 255) * (1 - tx) + (m[y0 * mw + x1] & 255) * tx;
                float b = (m[y1 * mw + x0] & 255) * (1 - tx) + (m[y1 * mw + x1] & 255) * tx;
                out[y * w + x] = (a * (1 - ty) + b * ty) > 127f;
            }
        }
        return out;
    }

    /** Ubah ukuran mask 8-bit (bilinear), mempertahankan nilai lembut. */
    public static byte[] resizeBytes(byte[] m, int mw, int mh, int w, int h) {
        byte[] out = new byte[w * h];
        for (int y = 0; y < h; y++) {
            float fy = (y + 0.5f) * mh / h - 0.5f;
            int y0 = (int) Math.floor(fy);
            float ty = fy - y0;
            int y1 = Math.min(mh - 1, y0 + 1);
            y0 = Math.max(0, y0);
            for (int x = 0; x < w; x++) {
                float fx = (x + 0.5f) * mw / w - 0.5f;
                int x0 = (int) Math.floor(fx);
                float tx = fx - x0;
                int x1 = Math.min(mw - 1, x0 + 1);
                x0 = Math.max(0, x0);
                float a = (m[y0 * mw + x0] & 255) * (1 - tx) + (m[y0 * mw + x1] & 255) * tx;
                float b = (m[y1 * mw + x0] & 255) * (1 - tx) + (m[y1 * mw + x1] & 255) * tx;
                out[y * w + x] = (byte) Math.round(a * (1 - ty) + b * ty);
            }
        }
        return out;
    }

    public static boolean[] toBool(byte[] m) {
        boolean[] o = new boolean[m.length];
        for (int i = 0; i < m.length; i++) o[i] = m[i] != 0;
        return o;
    }

    /**
     * Beri label 1..n untuk setiap komponen bersambung dari mask (>127). Maks 255 komponen
     * (yang terkecil dibuang). Dipakai untuk memisahkan orang satu per satu.
     */
    public static byte[] labelComponents(byte[] m, int w, int h, int minArea) {
        byte[] labels = new byte[w * h];
        int[] queue = new int[w * h];
        int next = 1;
        for (int s = 0; s < w * h && next < 255; s++) {
            if ((m[s] & 255) <= 127 || labels[s] != 0) continue;
            int head = 0, tail = 0;
            queue[tail++] = s;
            labels[s] = (byte) next;
            while (head < tail) {
                int p = queue[head++];
                int px = p % w, py = p / w;
                for (int k = 0; k < 4; k++) {
                    int nx = px + (k == 0 ? -1 : k == 1 ? 1 : 0);
                    int ny = py + (k == 2 ? -1 : k == 3 ? 1 : 0);
                    if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                    int q = ny * w + nx;
                    if ((m[q] & 255) > 127 && labels[q] == 0) {
                        labels[q] = (byte) next;
                        queue[tail++] = q;
                    }
                }
            }
            if (tail < minArea) {
                for (int i = 0; i < tail; i++) labels[queue[i]] = 0;
            } else {
                next++;
            }
        }
        return labels;
    }
}
