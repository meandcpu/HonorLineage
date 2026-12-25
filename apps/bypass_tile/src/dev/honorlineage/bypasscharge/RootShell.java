package dev.honorlineage.bypasscharge;

import android.util.Log;

import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicInteger;

final class RootShell {
    private static final String TAG = "ChargeControlRoot";
    private static final String MARKER_PREFIX = "__HL_DONE_";

    private final AtomicInteger seqGen = new AtomicInteger(0);
    private Process process;
    private BufferedWriter stdin;
    private BufferedReader stdout;

    static final class CmdResult {
        final int exitCode;
        final String output;

        CmdResult(int exitCode, String output) {
            this.exitCode = exitCode;
            this.output = output;
        }
    }

    synchronized CmdResult exec(String script) {
        CmdResult first = tryExec(script);
        if (first != null) {
            return first;
        }
        resetLocked();
        CmdResult retry = tryExec(script);
        if (retry != null) {
            return retry;
        }
        resetLocked();
        return new CmdResult(-1, "root shell unavailable");
    }

    private CmdResult tryExec(String script) {
        try {
            ensureOpenLocked();
            int seq = seqGen.incrementAndGet();
            String marker = MARKER_PREFIX + seq + "__:";
            stdin.write(script);
            if (!script.endsWith("\n")) {
                stdin.write('\n');
            }
            stdin.write("rc=$?; printf '\\n" + marker + "%d\\n' \"$rc\"\n");
            stdin.flush();

            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = stdout.readLine()) != null) {
                if (line.startsWith(marker)) {
                    int rc = -1;
                    try {
                        rc = Integer.parseInt(line.substring(marker.length()).trim());
                    } catch (NumberFormatException ignored) {
                    }
                    return new CmdResult(rc, sb.toString().trim());
                }
                if (sb.length() > 0) {
                    sb.append('\n');
                }
                sb.append(line);
            }
            Log.w(TAG, "root shell EOF before marker " + seq);
            return null;
        } catch (IOException e) {
            Log.w(TAG, "root shell IO error: " + e.getMessage());
            return null;
        }
    }

    private void ensureOpenLocked() throws IOException {
        if (process != null && stdin != null && stdout != null) {
            try {
                process.exitValue();
                resetLocked();
            } catch (IllegalThreadStateException stillAlive) {
                return;
            }
        }
        IOException lastErr = null;
        String[] candidates = {"/system/bin/su", "su"};
        for (String suBin : candidates) {
            try {
                Process p = new ProcessBuilder(suBin)
                        .redirectErrorStream(true)
                        .start();
                BufferedWriter w = new BufferedWriter(
                        new OutputStreamWriter(p.getOutputStream(), StandardCharsets.UTF_8));
                BufferedReader r = new BufferedReader(
                        new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8));
                process = p;
                stdin = w;
                stdout = r;
                return;
            } catch (IOException e) {
                lastErr = e;
                Log.w(TAG, "failed to spawn " + suBin + ": " + e.getMessage());
            }
        }
        if (lastErr != null) {
            throw lastErr;
        }
        throw new IOException("no su binary");
    }

    private void resetLocked() {
        if (stdin != null) {
            try {
                stdin.close();
            } catch (IOException ignored) {
            }
            stdin = null;
        }
        if (stdout != null) {
            try {
                stdout.close();
            } catch (IOException ignored) {
            }
            stdout = null;
        }
        if (process != null) {
            process.destroy();
            process = null;
        }
    }

    synchronized void close() {
        if (stdin != null) {
            try {
                stdin.write("exit\n");
                stdin.flush();
            } catch (IOException ignored) {
            }
        }
        resetLocked();
    }
}
