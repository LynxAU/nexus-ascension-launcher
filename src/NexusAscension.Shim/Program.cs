// NexusAscensionShim: starts WildStar64.exe with an exact lpCommandLine, inside Wine/Proton.
//
// The WildStar client's arg parser expects the argv[0]-shifted form: the first command-line token is the first flag
// ("/auth ..."), not the exe path. Wine's command line always prepends the exe path, which makes the client fall back
// to the retail launcher. This shim calls CreateProcess with lpApplicationName and a caller-built lpCommandLine, as
// the retail launcher does (our own trace, docs/client-launch.md).
//
// Reads launch.ini next to this exe (the Nexus Ascension launcher writes it):
//   [launch]
//   exe=C:\...\Client64\WildStar64.exe
//   args=/auth <host> /authNc <host> /lang en /patcher <host> /SettingsKey WildStar /realmDataCenterId 9 [/account <login> /password <one-time secret>]
//
// A launch that logs in carries a one-time secret. As soon as CreateProcess returns (started or not), the shim removes
// the login from launch.ini, so it doesn't stay on disk. Nothing is logged.

using System.Runtime.InteropServices;
using System.Text;

namespace NexusAscension.Shim;

static class Program
{
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Ansi)]
    static extern bool CreateProcessA(
        string lpApplicationName, StringBuilder lpCommandLine, IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes, bool bInheritHandles, uint dwCreationFlags,
        IntPtr lpEnvironment, string? lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    static extern int MessageBoxA(IntPtr hWnd, string text, string caption, uint type);

    [StructLayout(LayoutKind.Sequential)]
    struct STARTUPINFO
    {
        public int cb;
        public IntPtr lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION
    {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    const string Caption = "Nexus Ascension";

    [STAThread]
    static int Main()
    {
        string dir = AppContext.BaseDirectory;
        string iniPath = Path.Combine(dir, "launch.ini");
        if (!File.Exists(iniPath))
        {
            MessageBoxA(IntPtr.Zero, $"launch.ini not found at {iniPath}", Caption, 0x10);
            return 1;
        }

        string? exe = null, args = null;
        foreach (string raw in File.ReadAllLines(iniPath))
        {
            string line = raw.Trim();
            if (line.StartsWith("exe=", StringComparison.OrdinalIgnoreCase)) exe = line[4..].Trim();
            else if (line.StartsWith("args=", StringComparison.OrdinalIgnoreCase)) args = line[5..].Trim();
        }

        if (string.IsNullOrEmpty(exe) || string.IsNullOrEmpty(args))
        {
            MessageBoxA(IntPtr.Zero, "launch.ini is missing exe= or args=", Caption, 0x10);
            return 1;
        }

        string workDir = Path.GetDirectoryName(Path.GetFullPath(Path.Combine(dir, exe))) ?? dir;

        var si = new STARTUPINFO { cb = Marshal.SizeOf<STARTUPINFO>() };
        // lpCommandLine must be mutable: CreateProcess may write into it.
        var cmdline = new StringBuilder(args);
        bool started = CreateProcessA(exe!, cmdline, IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero, workDir, ref si, out _);
        int error = Marshal.GetLastWin32Error();
        cmdline.Clear();
        ScrubSecrets(iniPath);
        if (!started)
        {
            MessageBoxA(IntPtr.Zero, $"Couldn't start the game (CreateProcess error {error}).", Caption, 0x10);
            return error;
        }
        return 0;
    }

    // The client has its copy of the command line now; drop the one-time secrets from the file.
    static void ScrubSecrets(string iniPath)
    {
        try
        {
            string[] lines = File.ReadAllLines(iniPath);
            for (int i = 0; i < lines.Length; i++)
                if (lines[i].TrimStart().StartsWith("args=", StringComparison.OrdinalIgnoreCase))
                    lines[i] = System.Text.RegularExpressions.Regex.Replace(lines[i],
                        @"\s*(?<![^\s])[/-](?:account|password|authtoken)\s+\S+", "",
                        System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            File.WriteAllLines(iniPath, lines);
        }
        catch
        {
            // best effort: the secret is single-use and expires within a minute anyway
        }
    }
}
