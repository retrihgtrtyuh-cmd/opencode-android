package com.opencode.launcher;

import android.content.Context;
import android.util.Log;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.zip.GZIPInputStream;

/**
 * Catalogo de modelos empaquetado con RouterAI como proveedor integrado.
 *
 * El runtime v2 construye la lista de proveedores/integraciones desde un
 * catalogo models.dev. El catalogo incluido en el binario no trae RouterAI,
 * asi que el APK trae una copia (snapshot de opencode 2.2.7 + RouterAI) y se
 * la pasa al servidor con OPENCODE_MODELS_PATH. Con eso RouterAI aparece en
 * el dialogo de conexion con la forma normal de API Key y sus modelos, igual
 * que OpenRouter u otros proveedores OpenAI-compatible.
 */
final class BuiltinModelsCatalog {
    private static final String TAG = "OpenCodeLocal";
    private static final String ASSET = "models-routerai.catalog";
    private static final String FILE_NAME = "models.json";
    private static final String MARKER_NAME = ".models-routerai.version";

    private BuiltinModelsCatalog() {
    }

    /**
     * Descomprime el catalogo en {@code dir} si esta instalada otra version
     * de la app y devuelve el fichero que debe recibir el runtime como
     * OPENCODE_MODELS_PATH.
     */
    static File install(Context app, File dir) throws IOException {
        if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) {
            throw new IOException("no se pudo crear " + dir);
        }
        File dest = new File(dir, FILE_NAME);
        File marker = new File(dir, MARKER_NAME);
        String version = Integer.toString(BuildConfig.VERSION_CODE);
        if (dest.isFile() && dest.length() > 0 && version.equals(readMarker(marker))) {
            return dest;
        }

        File tmp = new File(dir, FILE_NAME + ".tmp");
        try (InputStream raw = app.getAssets().open(ASSET);
                GZIPInputStream in = new GZIPInputStream(raw);
                FileOutputStream out = new FileOutputStream(tmp)) {
            byte[] buf = new byte[64 * 1024];
            int n;
            while ((n = in.read(buf)) > 0) {
                out.write(buf, 0, n);
            }
            out.getFD().sync();
        } catch (IOException e) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
            throw e;
        }
        if (!tmp.renameTo(dest)) {
            try (InputStream in = new FileInputStream(tmp);
                    FileOutputStream out = new FileOutputStream(dest)) {
                byte[] buf = new byte[64 * 1024];
                int n;
                while ((n = in.read(buf)) > 0) {
                    out.write(buf, 0, n);
                }
            }
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
        }
        //noinspection ResultOfMethodCallIgnored
        dest.setReadable(true, false);
        writeMarker(marker, version);
        Log.i(TAG, "catalogo de modelos con RouterAI instalado en " + dest);
        return dest;
    }

    private static String readMarker(File marker) {
        if (!marker.isFile()) return "";
        try (InputStream in = new FileInputStream(marker)) {
            byte[] buf = new byte[64];
            int n = in.read(buf);
            return n <= 0 ? "" : new String(buf, 0, n, StandardCharsets.UTF_8).trim();
        } catch (IOException e) {
            return "";
        }
    }

    private static void writeMarker(File marker, String version) {
        File tmp = new File(marker.getParentFile(), marker.getName() + ".tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(version.getBytes(StandardCharsets.UTF_8));
        } catch (IOException e) {
            Log.w(TAG, "no se pudo escribir la marca del catalogo: " + e);
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
            return;
        }
        if (!tmp.renameTo(marker)) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
        }
    }
}
