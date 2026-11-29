using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// Starts the client natively on Windows with an exact command line — what the shim does
/// under Wine. The client's arg parser expects the argv[0]-shifted form (the first token is
/// "/auth …", not the exe path); Process.Start always prepends the path, which sends the
/// client to the retail CEF launcher (docs/client-launch.md). CreateProcess with
/// lpApplicationName plus our own lpCommandLine avoids that.
/// </summary>
[SupportedOSPlatform("windows")]
static class WindowsLaunch
{
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessW(
        string lpApplicationName, StringBuilder lpCommandLine, IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes, bool bInheritHandles, uint dwCreationFlags,
        IntPtr lpEnvironment, string? lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr handle);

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

    /// <summary>Runs <paramref name="exe"/> from its own folder with exactly <paramref name="args"/>.</summary>
    public static Process? Start(string exe, string args)
    {
        var si = new STARTUPINFO { cb = Marshal.SizeOf<STARTUPINFO>() };
        // lpCommandLine must be mutable: CreateProcess may write into it.
        var cmdline = new StringBuilder(args);
        if (!CreateProcessW(exe, cmdline, IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero,
                Path.GetDirectoryName(exe), ref si, out PROCESS_INFORMATION pi))
            throw new Win32Exception(Marshal.GetLastWin32Error());

        cmdline.Clear(); // the line may hold a one-time password; the client has its own copy now
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        try
        {
            return Process.GetProcessById(pi.dwProcessId);
        }
        catch (ArgumentException)
        {
            return null; // already exited
        }
    }
}
