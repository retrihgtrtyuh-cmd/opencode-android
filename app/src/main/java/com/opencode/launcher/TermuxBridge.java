package com.opencode.launcher;

import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.util.Log;

import androidx.core.content.ContextCompat;

import java.io.IOException;
import java.net.HttpURLConnection;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * Puente con Termux (RUN_COMMAND) para arrancar el servidor opencode que ya
 * vive dentro del proot del usuario sin abrir Termux a mano.
 *
 * Requisitos en el dispositivo:
 *  - Termux instalado con allow-external-apps = true en termux.properties
 *  - esta app con el permiso de Android com.termux.permission.RUN_COMMAND
 *  - script ejecutable (chmod +x) en ~/.termux/tasker/start-opencode-server.sh
 */
final class TermuxBridge {
    private static final String TAG = "OpenCodeTermux";

    static final String PKG = "com.termux";
    static final String ACTION_RUN_COMMAND = "com.termux.RUN_COMMAND";
    static final String SERVICE_RUN_COMMAND = "com.termux.app.RunCommandService";
    static final String PERMISSION = "com.termux.permission.RUN_COMMAND";
    static final String TERMUX_HOME = "/data/data/com.termux/files/home";
    static final String DEFAULT_SCRIPT =
            TERMUX_HOME + "/.termux/tasker/start-opencode-server.sh";

    private static final String EXTRA_PATH = "com.termux.RUN_COMMAND_PATH";
    private static final String EXTRA_ARGUMENTS = "com.termux.RUN_COMMAND_ARGUMENTS";
    private static final String EXTRA_WORKDIR = "com.termux.RUN_COMMAND_WORKDIR";
    private static final String EXTRA_BACKGROUND = "com.termux.RUN_COMMAND_BACKGROUND";
    private static final String EXTRA_SESSION_ACTION = "com.termux.RUN_COMMAND_SESSION_ACTION";
    private static final String EXTRA_LABEL = "com.termux.RUN_COMMAND_COMMAND_LABEL";
    private static final String EXTRA_DESCRIPTION = "com.termux.RUN_COMMAND_COMMAND_DESCRIPTION";

    private static final long START_TIMEOUT_MS = 60_000;
    private static final long RESEND_AFTER_MS = 12_000;

    static final String PROBLEM_MISSING = "termux_missing";
    static final String PROBLEM_PERMISSION = "termux_permission";
    static final String PROBLEM_SCRIPT = "termux_script";
    static final String PROBLEM_NOT_STARTED = "termux_not_started";

    private TermuxBridge() {
    }

    static boolean installed(Context ctx) {
        try {
            ctx.getPackageManager().getPackageInfo(PKG, 0);
            return true;
        } catch (PackageManager.NameNotFoundException e) {
            return false;
        } catch (Exception e) {
            return false;
        }
    }

    static boolean hasPermission(Context ctx) {
        try {
            return ContextCompat.checkSelfPermission(ctx, PERMISSION)
                    == PackageManager.PERMISSION_GRANTED;
        } catch (Exception e) {
            return false;
        }
    }

    /** Codigo del problema que impide lanzar el script, o null si todo listo. */
    static String preflightProblem(Context ctx) {
        if (!installed(ctx)) return PROBLEM_MISSING;
        if (!hasPermission(ctx)) return PROBLEM_PERMISSION;
        String script = LocalRuntime.termuxScriptPath(ctx);
        if (script == null || script.isEmpty() || !script.startsWith("/")) {
            return PROBLEM_SCRIPT;
        }
        return null;
    }

    static boolean ready(Context ctx) {
        return preflightProblem(ctx) == null;
    }

    static String hint(Context ctx, String problem) {
        if (PROBLEM_MISSING.equals(problem)) {
            return ServerWatch.t(ctx,
                    "Termux no está instalado. Instala Termux (F-Droid/GitHub) o cambia "
                            + "el modo del servidor a Local en Opciones.",
                    "Termux is not installed. Install Termux (F-Droid/GitHub) or switch "
                            + "the server mode to Local in Options.");
        }
        if (PROBLEM_PERMISSION.equals(problem)) {
            return ServerWatch.t(ctx,
                    "Falta el permiso RUN_COMMAND de Termux. En Android: Ajustes > Apps > "
                            + "OpenCode > Permisos > Ejecutar comandos en Termux "
                            + "(com.termux.permission.RUN_COMMAND).",
                    "The Termux RUN_COMMAND permission is missing. In Android: Settings > "
                            + "Apps > OpenCode > Permissions > Run commands in Termux "
                            + "(com.termux.permission.RUN_COMMAND).");
        }
        if (PROBLEM_SCRIPT.equals(problem)) {
            return ServerWatch.t(ctx,
                    "La ruta del script de Termux debe ser absoluta "
                            + "(por ejemplo /data/data/com.termux/files/home/.termux/tasker/"
                            + "start-opencode-server.sh).",
                    "The Termux script path must be absolute "
                            + "(for example /data/data/com.termux/files/home/.termux/tasker/"
                            + "start-opencode-server.sh).");
        }
        String script = LocalRuntime.termuxScriptPath(ctx);
        return ServerWatch.t(ctx,
                "Termux no arrancó el servidor en el tiempo esperado. Comprueba que:\n"
                        + "1) En Termux ~/.termux/termux.properties tiene "
                        + "allow-external-apps = true (y ejecuta termux-reload-settings).\n"
                        + "2) Android > Ajustes > Apps > OpenCode > Permisos tiene "
                        + "RUN_COMMAND activado.\n"
                        + "3) El script " + script + " existe y es ejecutable (chmod +x).",
                "Termux did not start the server in time. Check that:\n"
                        + "1) In Termux ~/.termux/termux.properties has "
                        + "allow-external-apps = true (then run termux-reload-settings).\n"
                        + "2) Android > Settings > Apps > OpenCode > Permissions has "
                        + "RUN_COMMAND enabled.\n"
                        + "3) The script " + script + " exists and is executable (chmod +x).");
    }

    static boolean portOpen(int port) {
        try (Socket s = new Socket()) {
            s.connect(new InetSocketAddress("127.0.0.1", port), 700);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * Health-check rapido del servidor del puerto. Acepta 200 (servidor
     * nuestro con la contrasena) y 401 (servidor vivo con otra contrasena o
     * Basic auth pendiente), tal como pide el modo Termux.
     */
    static boolean isServerAlive(int port, String password) {
        if (httpAlive(port, "/api/info", password)) return true;
        return httpAlive(port, "/", password);
    }

    private static boolean httpAlive(int port, String path, String password) {
        HttpURLConnection c = null;
        try {
            URL url = new URL("http://127.0.0.1:" + port + path);
            c = (HttpURLConnection) url.openConnection();
            c.setConnectTimeout(800);
            c.setReadTimeout(1500);
            c.setUseCaches(false);
            c.setInstanceFollowRedirects(false);
            c.setRequestMethod("GET");
            if (password != null && !password.isEmpty()) {
                String raw = "opencode:" + password;
                c.setRequestProperty("Authorization", "Basic " + Base64.getEncoder()
                        .encodeToString(raw.getBytes(StandardCharsets.UTF_8)));
            }
            int code = c.getResponseCode();
            return code == 200 || code == 401;
        } catch (Exception e) {
            Log.d(TAG, "health " + port + path + ": " + e);
            return false;
        } finally {
            if (c != null) c.disconnect();
        }
    }

    /**
     * Si el servidor ya responde, no hace nada. Si no, envia el Intent
     * RUN_COMMAND al script y espera a que el puerto/servidor levante.
     * Devuelve true si el servidor quedo vivo.
     */
    static boolean ensureStarted(Context ctx, int port, String password) throws IOException {
        if (isServerAlive(port, password)) {
            Log.i(TAG, "servidor Termux ya responde en 127.0.0.1:" + port);
            return true;
        }
        String problem = preflightProblem(ctx);
        if (problem != null) {
            throw new IOException(hint(ctx, problem));
        }
        String script = LocalRuntime.termuxScriptPath(ctx);
        long start = System.currentTimeMillis();
        sendStartIntent(ctx, script, port, password);
        boolean resent = false;
        long deadline = start + START_TIMEOUT_MS;
        while (System.currentTimeMillis() < deadline) {
            if (isServerAlive(port, password)) {
                Log.i(TAG, "servidor Termux arrancado en 127.0.0.1:" + port);
                return true;
            }
            long elapsed = System.currentTimeMillis() - start;
            if (!resent && elapsed >= RESEND_AFTER_MS && !portOpen(port)) {
                resent = true;
                try {
                    sendStartIntent(ctx, script, port, password);
                } catch (Exception e) {
                    Log.w(TAG, "reenvio RUN_COMMAND fallo: " + e);
                }
            }
            try {
                Thread.sleep(500);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                return false;
            }
        }
        return isServerAlive(port, password);
    }

    /** Pide al script de Termux que pare el servidor del puerto indicado. */
    static void stop(Context ctx, int port) {
        String problem = preflightProblem(ctx);
        if (problem != null) {
            Log.w(TAG, "parada de Termux omitida: " + problem);
            return;
        }
        try {
            sendIntent(ctx, LocalRuntime.termuxScriptPath(ctx),
                    new String[]{"stop", Integer.toString(port)},
                    "Stop OpenCode server",
                    "Stop OpenCode server on 127.0.0.1:" + port);
            Log.i(TAG, "RUN_COMMAND stop enviado para el puerto " + port);
        } catch (Exception e) {
            Log.w(TAG, "no se pudo enviar stop RUN_COMMAND: " + e);
        }
    }

    private static void sendStartIntent(Context ctx, String script, int port, String password)
            throws IOException {
        sendIntent(ctx, script,
                new String[]{Integer.toString(port), password == null ? "" : password},
                "OpenCode server",
                "OpenCode server on 127.0.0.1:" + port);
        Log.i(TAG, "RUN_COMMAND enviado: " + script + " " + port);
    }

    private static void sendIntent(Context ctx, String script, String[] args,
            String label, String description) throws IOException {
        Intent i = new Intent(ACTION_RUN_COMMAND);
        i.setClassName(PKG, SERVICE_RUN_COMMAND);
        i.putExtra(EXTRA_PATH, script);
        i.putExtra(EXTRA_ARGUMENTS, args);
        i.putExtra(EXTRA_WORKDIR, TERMUX_HOME);
        i.putExtra(EXTRA_BACKGROUND, true);
        // 3 = mantener sesion actual y no abrir la actividad de Termux.
        i.putExtra(EXTRA_SESSION_ACTION, "3");
        i.putExtra(EXTRA_LABEL, label);
        i.putExtra(EXTRA_DESCRIPTION, description);
        try {
            try {
                ctx.startService(i);
            } catch (IllegalStateException e) {
                // En segundo plano Android exige arrancar como foreground
                // service; RunCommandService llama a startForeground() el solo.
                ContextCompat.startForegroundService(ctx, i);
            }
        } catch (SecurityException e) {
            throw new IOException(hint(ctx, PROBLEM_PERMISSION), e);
        } catch (Exception e) {
            throw new IOException(ServerWatch.t(ctx,
                    "No se pudo enviar RUN_COMMAND a Termux: " + e,
                    "Could not send RUN_COMMAND to Termux: " + e), e);
        }
    }
}
