// Double-click launcher for eject.ps1, which must be in the same folder.
// Build: csc /target:exe /win32icon:eject.ico "/out:..\Eject USB.exe" launcher.cs
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;

[assembly: AssemblyTitle("Eject USB")]
[assembly: AssemblyProduct("Eject USB")]
[assembly: AssemblyVersion("1.0.0.0")]

static class Launcher {
    [DllImport("kernel32.dll")]
    static extern uint GetConsoleProcessList(uint[] ids, uint count);

    static int Main(string[] args) {
        // Alone in the console means it was double-clicked, so keep the window open at the end.
        bool ownWindow = GetConsoleProcessList(new uint[4], 4) == 1;
        int code = 1;
        try {
            if (ownWindow) Console.Title = "Eject USB";
            string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "eject.ps1");
            if (!File.Exists(script)) {
                Console.WriteLine("  eject.ps1 is missing. Keep it in the same folder as this app.");
            }
            else {
                string system = Environment.GetFolderPath(Environment.SpecialFolder.System);
                string line = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"" + script + "\"";
                foreach (string a in args) line += " \"" + a.Replace("\"", "").TrimEnd('\\') + "\"";
                ProcessStartInfo info = new ProcessStartInfo(Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe"), line);
                info.UseShellExecute = false;
                info.WorkingDirectory = Path.GetPathRoot(system);
                using (Process p = Process.Start(info)) { p.WaitForExit(); code = p.ExitCode; }
            }
        }
        catch (Exception e) { Console.WriteLine("  Could not start: " + e.Message); }
        if (ownWindow) { Console.Write("  Press Enter to close"); Console.ReadLine(); }
        return code;
    }
}
