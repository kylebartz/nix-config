// Serves ReVa's MCP server (127.0.0.1:8080) for the program this headless run opened, until the
// file named by BT_GHIDRA_STOP appears. analyzeHeadless saves the program once this returns; the
// script runs inside its transaction and cannot save it itself. Started by `bt ghidra start`,
// whose unit's ExecStop creates that file, so `systemctl --user stop` (and logout) save too.
//@category bt
import ghidra.app.script.GhidraScript;
import ghidra.program.model.listing.Program;
import java.io.File;
import reva.headless.RevaHeadlessLauncher;
import reva.plugin.RevaProgramManager;

public class BtRevaServe extends GhidraScript {
    @Override
    public void run() throws Exception {
        File stop = new File(System.getenv("BT_GHIDRA_STOP"));
        Program program = currentProgram;
        // ReVa's tools find programs by project path among the registered ones
        RevaProgramManager.registerProgram(program);
        // no config file: ReVa's defaults, localhost only on port 8080
        RevaHeadlessLauncher launcher = new RevaHeadlessLauncher(null, false);
        try {
            launcher.start();
            if (!launcher.waitForServer(60_000)) {
                throw new RuntimeException("ReVa's MCP server did not start");
            }
            println("bt: ReVa serving " + program.getDomainFile().getPathname()
                + " on 127.0.0.1:" + launcher.getPort());
            while (!stop.exists() && !monitor.isCancelled()) {
                Thread.sleep(500);
            }
            println("bt: stopping; analyzeHeadless saves the program");
        } finally {
            launcher.stop();
            RevaProgramManager.unregisterProgram(program);
        }
    }
}
