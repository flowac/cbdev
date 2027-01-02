<#
.SYNOPSIS
    OS-kernel FIFO resource lock broker, Win32 Job Object runner, and pre-acquire reconciler
    for multi-agent Cyberpunk 2077 (Patch 2.51) Windows timesharing.

.DESCRIPTION
    Serializes exclusive Windows host resources using OS-kernel FileShare.None locks,
    hierarchical deadlock-free acquisition (global index 1..7), PID-reuse-safe FIFO queues,
    and Win32 Job Objects (JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE).

    Global Save-Journal Producer Contract (active_save_journal.json, schemaVersion: 1):
      Written atomically by a live GITL test runner BEFORE staging disposable saves:
      {
        "schemaVersion": 1,
        "runId": "<id>",
        "savedGamesDir": "<SavedGames>",
        "stagedSlotName": "ManualSave-901",
        "stagedSlotDir": "<SavedGames>\\ManualSave-901",
        "preExistingVolatileSaves": ["AutoSave-0"],
        "backupZipPath": "<BrokerRoot>\\saves\\backups\\<runId>.zip",
        "runStartUtcTicks": 639000000000000000,
        "runMaxEndUtcTicks": 639000010200000000
      }

    Option 1 Direct-Launch Autodetect & Cooldown State (<BrokerRoot>\state\):
      - managed_game.json: active managed PID + creation ticks
      - human_activity.json (schemaVersion: 1): last observed unmanaged game or
        unobserved save/remotecache write + post-exit cooldown_until_utc_ticks
      - last_managed_exit.json (schemaVersion: 1): last managed game exit & save settle ticks

    Exit-Code Contract:
      0   = Success (or wrapped payload exited 0)
      2   = CLI usage error, invalid parameter, or disallowed nested lock-upgrade
      20  = Blocked by HUMAN_PAUSE sentinel
      21  = Human-owned / unmanaged game process is running or post-exit cooldown active
      22  = Lock acquisition timed out (-AcquireTimeoutSeconds)
      23  = Pre-acquire probe / version / Steam dialog / save-journal / HUMAN_SAVE_GUARD gate failed
      124 = Wrapped payload exceeded -MaxRunSeconds (terminated via Win32 Job Object)
      *   = Exact Win32 exit code passthrough from wrapped payload (GetExitCodeProcess)
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('run', 'hold', 'status', 'pause', 'resume', 'reconcile')]
    [string]$Verb,

    [string]$LockProfile = '',
    [string]$Worktree = '.',
    [string]$BrokerRoot = '',
    [string]$GameDir = '',
    [string]$SavedGamesDir = '',
    [string]$CetHarnessDir = '',
    [string]$GameProcessName = 'Cyberpunk2077',
    [string]$SteamUserdataDir = '',
    [int]$CooldownSeconds = 30,
    [int]$MaxRunSeconds = 0,
    [int]$AcquireTimeoutSeconds = 0,
    [int]$PollMs = 500,
    [int]$MinVramMiB = -1,
    [int]$KeepBackupZips = 8,

    [string[]]$Skip = @(),

    [switch]$Json,
    [string]$Reason = '',
    [string[]]$Command = @(),
    [string]$CommandBase64 = '',

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$RemainingCommandArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Normalize -Skip (supports both PS arrays and comma-separated -File args)
$NormalizedSkip = New-Object System.Collections.ArrayList
$ValidSkipValues = @('Reconcile', 'Desktop', 'Vram', 'Version', 'SteamDialog')
foreach ($sRaw in @($Skip)) {
    if ([string]::IsNullOrWhiteSpace($sRaw)) { continue }
    foreach ($tok in ($sRaw -split ',')) {
        $t = $tok.Trim()
        if ([string]::IsNullOrEmpty($t)) { continue }
        $matched = $false
        foreach ($v in $ValidSkipValues) {
            if ($t -ieq $v) {
                [void]$NormalizedSkip.Add($v)
                $matched = $true
                break
            }
        }
        if (-not $matched) {
            [Console]::Error.WriteLine("Invalid -Skip value '$t'. Allowed: $($ValidSkipValues -join ', ').")
            exit 2
        }
    }
}

# Combine -CommandBase64 or -Command with any trailing args passed via powershell.exe -File
$FullCommand = New-Object System.Collections.ArrayList
if (-not [string]::IsNullOrWhiteSpace($CommandBase64)) {
    try {
        $rawBytes = [System.Convert]::FromBase64String($CommandBase64)
        $jsonText = [System.Text.Encoding]::UTF8.GetString($rawBytes)
        $decoded = ConvertFrom-Json -InputObject $jsonText
        foreach ($tok in @($decoded)) {
            if ($null -ne $tok) { [void]$FullCommand.Add([string]$tok) }
        }
    } catch {
        [Console]::Error.WriteLine("Invalid -CommandBase64 payload (expected base64 UTF-8 JSON string array): $($_.Exception.Message)")
        exit 2
    }
    if ($FullCommand.Count -eq 0) {
        [Console]::Error.WriteLine('Invalid -CommandBase64 payload: decoded command array is empty.')
        exit 2
    }
} else {
    foreach ($c in @($Command)) {
        if ($null -ne $c) { [void]$FullCommand.Add([string]$c) }
    }
    foreach ($r in @($RemainingCommandArgs)) {
        if ($null -ne $r) { [void]$FullCommand.Add([string]$r) }
    }
}
$Command = [string[]]@($FullCommand)

# ---------------------------------------------------------------------------
# Win32 P/Invoke Helper (x64 & SysWOW64 compatible)
# ---------------------------------------------------------------------------
if (-not ([System.Management.Automation.PSTypeName]'CpLockNative').Type) {
    $csharpCode = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class CpLockNative
{
    public const uint PROCESS_TERMINATE = 0x0001;
    public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    public const uint SYNCHRONIZE = 0x00100000;
    public const uint STILL_ACTIVE = 259;
    public const int ERROR_ACCESS_DENIED = 5;
    public const int ERROR_INVALID_PARAMETER = 87;

    public const uint CREATE_SUSPENDED = 0x00000004;
    public const uint STARTF_USESTDHANDLES = 0x00000100;
    public const uint HANDLE_FLAG_INHERIT = 0x00000001;
    public const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000;
    public const int JobObjectAssociateCompletionPortInformation = 7;
    public const int JobObjectExtendedLimitInformation = 9;
    public const uint JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO = 4;
    public const uint WAIT_OBJECT_0 = 0x00000000;
    public const uint WAIT_TIMEOUT = 0x00000102;
    public const uint INFINITE = 0xFFFFFFFF;
    public const int STD_INPUT_HANDLE = -10;
    public const int STD_OUTPUT_HANDLE = -11;
    public const int STD_ERROR_HANDLE = -12;
    public const uint GENERIC_READ = 0x80000000;
    public const uint FILE_SHARE_READ = 0x00000001;
    public const uint FILE_SHARE_WRITE = 0x00000002;
    public const uint OPEN_EXISTING = 3;
    public const uint FILE_ATTRIBUTE_NORMAL = 0x00000080;

    [StructLayout(LayoutKind.Sequential)]
    public struct SECURITY_ATTRIBUTES
    {
        public int nLength;
        public IntPtr lpSecurityDescriptor;
        [MarshalAs(UnmanagedType.Bool)]
        public bool bInheritHandle;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct FILETIME
    {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
        public long ToTicks()
        {
            return ((long)dwHighDateTime << 32) | (uint)dwLowDateTime;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct JOBOBJECT_ASSOCIATE_COMPLETION_PORT
    {
        public IntPtr CompletionKey;
        public IntPtr CompletionPort;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO
    {
        public int cb;
        public string lpReserved;
        public string lpDesktop;
        public string lpTitle;
        public uint dwX;
        public uint dwY;
        public uint dwXSize;
        public uint dwYSize;
        public uint dwXCountChars;
        public uint dwYCountChars;
        public uint dwFillAttribute;
        public uint dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public uint dwProcessId;
        public uint dwThreadId;
    }

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetProcessTimes(IntPtr hProcess, out FILETIME lpCreationTime, out FILETIME lpExitTime, out FILETIME lpKernelTime, out FILETIME lpUserTime);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateJobObjectW(IntPtr lpJobAttributes, string lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetInformationJobObject(IntPtr hJob, int JobObjectInfoClass, ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION lpJobObjectInfo, uint cbJobObjectInfoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetInformationJobObject(IntPtr hJob, int JobObjectInfoClass, ref JOBOBJECT_ASSOCIATE_COMPLETION_PORT lpJobObjectInfo, uint cbJobObjectInfoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr CreateIoCompletionPort(IntPtr FileHandle, IntPtr ExistingCompletionPort, UIntPtr CompletionKey, uint NumberOfConcurrentThreads);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetQueuedCompletionStatus(IntPtr CompletionPort, out uint lpNumberOfBytesTransferred, out UIntPtr lpCompletionKey, out IntPtr lpOverlapped, uint dwMilliseconds);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool TerminateJobObject(IntPtr hJob, uint uExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern uint ResumeThread(IntPtr hThread);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetHandleInformation(IntPtr hObject, uint dwMask, uint dwFlags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateFileW(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        ref SECURITY_ATTRIBUTES lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CreateProcessW(
        string lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string lpCurrentDirectory,
        ref STARTUPINFO lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetProcessDPIAware();

    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool CloseDesktop(IntPtr hDesktop);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    public static long GetCurrentProcessCreationTicks()
    {
        FILETIME ct, et, kt, ut;
        if (!GetProcessTimes(GetCurrentProcess(), out ct, out et, out kt, out ut))
        {
            throw new InvalidOperationException("GetProcessTimes failed for current process.");
        }
        return ct.ToTicks();
    }

    // Returns: "Alive", "AliveAccessDenied", "Dead", "Reused"
    public static string CheckProcessLiveness(int pid, long expectedCreationTicks)
    {
        if (pid <= 0)
        {
            return "Dead";
        }
        IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
        if (h == IntPtr.Zero)
        {
            int err = Marshal.GetLastWin32Error();
            if (err == ERROR_ACCESS_DENIED)
            {
                return "AliveAccessDenied";
            }
            if (err == ERROR_INVALID_PARAMETER)
            {
                return "Dead";
            }
            return "Dead";
        }
        try
        {
            uint exitCode;
            if (!GetExitCodeProcess(h, out exitCode) || exitCode != STILL_ACTIVE)
            {
                return "Dead";
            }
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut))
            {
                return "Alive";
            }
            long actualTicks = ct.ToTicks();
            if (expectedCreationTicks > 0 && actualTicks != expectedCreationTicks)
            {
                return "Reused";
            }
            return "Alive";
        }
        finally
        {
            CloseHandle(h);
        }
    }

    public static long TryGetProcessCreationTicks(int pid)
    {
        if (pid <= 0) return 0;
        IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
        if (h == IntPtr.Zero) return 0;
        try
        {
            uint exitCode;
            if (!GetExitCodeProcess(h, out exitCode) || exitCode != STILL_ACTIVE) return 0;
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut)) return 0;
            return ct.ToTicks();
        }
        finally
        {
            CloseHandle(h);
        }
    }

    public static bool TerminateExactProcess(int pid, long expectedCreationTicks, int waitMs)
    {
        if (pid <= 0) return false;
        IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE, false, (uint)pid);
        if (h == IntPtr.Zero) return false;
        try
        {
            uint exitCode;
            if (!GetExitCodeProcess(h, out exitCode) || exitCode != STILL_ACTIVE)
            {
                return true;
            }
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut))
            {
                return false;
            }
            if (expectedCreationTicks > 0 && ct.ToTicks() != expectedCreationTicks)
            {
                return false;
            }
            TerminateProcess(h, 1);
            WaitForSingleObject(h, (uint)Math.Max(100, waitMs));
            return true;
        }
        finally
        {
            CloseHandle(h);
        }
    }

    public static string QuoteMsvcrtArg(string arg)
    {
        if (arg == null) return "\"\"";
        if (arg.Length == 0) return "\"\"";
        bool needsQuotes = false;
        for (int i = 0; i < arg.Length; i++)
        {
            char c = arg[i];
            if (c == ' ' || c == '\t' || c == '"' || c == '\n' || c == '\v')
            {
                needsQuotes = true;
                break;
            }
        }
        if (!needsQuotes) return arg;

        StringBuilder sb = new StringBuilder();
        sb.Append('"');
        int backslashes = 0;
        for (int i = 0; i < arg.Length; i++)
        {
            char c = arg[i];
            if (c == '\\')
            {
                backslashes++;
            }
            else if (c == '"')
            {
                sb.Append('\\', backslashes * 2 + 1);
                sb.Append('"');
                backslashes = 0;
            }
            else
            {
                if (backslashes > 0)
                {
                    sb.Append('\\', backslashes);
                    backslashes = 0;
                }
                sb.Append(c);
            }
        }
        if (backslashes > 0)
        {
            sb.Append('\\', backslashes * 2);
        }
        sb.Append('"');
        return sb.ToString();
    }

    public static string BuildCommandLine(string[] args)
    {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < args.Length; i++)
        {
            if (i > 0) sb.Append(' ');
            sb.Append(QuoteMsvcrtArg(args[i]));
        }
        return sb.ToString();
    }

    public static int RunInJobObject(string[] commandArgs, string workingDir, int maxRunSeconds)
    {
        if (commandArgs == null || commandArgs.Length == 0)
        {
            throw new ArgumentException("commandArgs cannot be empty.");
        }

        IntPtr hJob = CreateJobObjectW(IntPtr.Zero, null);
        if (hJob == IntPtr.Zero)
        {
            throw new InvalidOperationException("CreateJobObjectW failed: " + Marshal.GetLastWin32Error());
        }

        PROCESS_INFORMATION pi = new PROCESS_INFORMATION();
        IntPtr invalid = new IntPtr(-1);
        IntPtr hNul = invalid;
        IntPtr hIocp = IntPtr.Zero;
        try
        {
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            uint size = (uint)Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            if (!SetInformationJobObject(hJob, JobObjectExtendedLimitInformation, ref jeli, size))
            {
                throw new InvalidOperationException("SetInformationJobObject failed: " + Marshal.GetLastWin32Error());
            }

            hIocp = CreateIoCompletionPort(invalid, IntPtr.Zero, UIntPtr.Zero, 1);
            if (hIocp != IntPtr.Zero)
            {
                JOBOBJECT_ASSOCIATE_COMPLETION_PORT jacp = new JOBOBJECT_ASSOCIATE_COMPLETION_PORT();
                jacp.CompletionKey = hJob;
                jacp.CompletionPort = hIocp;
                uint acpSize = (uint)Marshal.SizeOf(typeof(JOBOBJECT_ASSOCIATE_COMPLETION_PORT));
                if (!SetInformationJobObject(hJob, JobObjectAssociateCompletionPortInformation, ref jacp, acpSize))
                {
                    CloseHandle(hIocp);
                    hIocp = IntPtr.Zero;
                }
            }

            IntPtr hIn = GetStdHandle(STD_INPUT_HANDLE);
            IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
            IntPtr hErr = GetStdHandle(STD_ERROR_HANDLE);
            if (hOut != IntPtr.Zero && hOut != invalid) SetHandleInformation(hOut, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
            if (hErr != IntPtr.Zero && hErr != invalid) SetHandleInformation(hErr, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);

            SECURITY_ATTRIBUTES sa = new SECURITY_ATTRIBUTES();
            sa.nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES));
            sa.lpSecurityDescriptor = IntPtr.Zero;
            sa.bInheritHandle = true;
            hNul = CreateFileW("NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, ref sa, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, IntPtr.Zero);
            IntPtr hStdInToUse = hIn;
            if (hNul != IntPtr.Zero && hNul != invalid)
            {
                hStdInToUse = hNul;
            }
            else if (hIn != IntPtr.Zero && hIn != invalid)
            {
                SetHandleInformation(hIn, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
            }

            STARTUPINFO si = new STARTUPINFO();
            si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
            si.dwFlags = STARTF_USESTDHANDLES;
            si.hStdInput = hStdInToUse;
            si.hStdOutput = hOut;
            si.hStdError = hErr;

            StringBuilder cmdLine = new StringBuilder(BuildCommandLine(commandArgs));
            bool created = CreateProcessW(
                null,
                cmdLine,
                IntPtr.Zero,
                IntPtr.Zero,
                true,
                CREATE_SUSPENDED,
                IntPtr.Zero,
                string.IsNullOrEmpty(workingDir) ? null : workingDir,
                ref si,
                out pi);

            if (!created)
            {
                throw new InvalidOperationException("CreateProcessW failed: " + Marshal.GetLastWin32Error());
            }

            if (!AssignProcessToJobObject(hJob, pi.hProcess))
            {
                int err = Marshal.GetLastWin32Error();
                TerminateProcess(pi.hProcess, 1);
                throw new InvalidOperationException("AssignProcessToJobObject failed: " + err);
            }

            if (ResumeThread(pi.hThread) == 0xFFFFFFFF)
            {
                int err = Marshal.GetLastWin32Error();
                TerminateJobObject(hJob, 1);
                throw new InvalidOperationException("ResumeThread failed: " + err);
            }

            uint waitMs = maxRunSeconds > 0 ? (uint)Math.Min((long)maxRunSeconds * 1000L, (long)int.MaxValue) : INFINITE;
            uint waitRes = WaitForSingleObject(pi.hProcess, waitMs);
            int finalExitCode = 1;
            if (waitRes == WAIT_TIMEOUT)
            {
                TerminateJobObject(hJob, 124);
                WaitForSingleObject(pi.hProcess, 5000);
                finalExitCode = 124;
            }
            else
            {
                uint exitCode = 1;
                GetExitCodeProcess(pi.hProcess, out exitCode);
                finalExitCode = unchecked((int)exitCode);
            }

            if (hIocp != IntPtr.Zero)
            {
                bool zeroActive = false;
                Stopwatch drainSw = Stopwatch.StartNew();
                while (drainSw.ElapsedMilliseconds < 10000)
                {
                    uint remaining = (uint)Math.Max(1, 10000 - drainSw.ElapsedMilliseconds);
                    uint msgId;
                    UIntPtr compKey;
                    IntPtr overlapped;
                    if (!GetQueuedCompletionStatus(hIocp, out msgId, out compKey, out overlapped, Math.Min(remaining, 250u)))
                    {
                        continue;
                    }
                    if (msgId == JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO)
                    {
                        zeroActive = true;
                        break;
                    }
                }
                if (!zeroActive)
                {
                    TerminateJobObject(hJob, 1);
                }
            }

            return finalExitCode;
        }
        finally
        {
            if (hNul != IntPtr.Zero && hNul != invalid) CloseHandle(hNul);
            if (pi.hThread != IntPtr.Zero) CloseHandle(pi.hThread);
            if (pi.hProcess != IntPtr.Zero) CloseHandle(pi.hProcess);
            if (hJob != IntPtr.Zero) CloseHandle(hJob);
            if (hIocp != IntPtr.Zero) CloseHandle(hIocp);
        }
    }

    public static bool CheckInputDesktop()
    {
        SetProcessDPIAware();
        IntPtr hDesk = OpenInputDesktop(0, false, 0x0001);
        if (hDesk == IntPtr.Zero) return false;
        CloseDesktop(hDesk);
        IntPtr fg = GetForegroundWindow();
        return fg != IntPtr.Zero;
    }

    public static string[] FindSteamConflictWindows()
    {
        List<string> hits = new List<string>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
        {
            if (!IsWindowVisible(hWnd)) return true;
            StringBuilder sb = new StringBuilder(512);
            int len = GetWindowTextW(hWnd, sb, sb.Capacity);
            if (len <= 0) return true;
            string title = sb.ToString();
            string lower = title.ToLowerInvariant();
            bool matchTitle =
                (lower.Contains("cloud") && (lower.Contains("conflict") || lower.Contains("sync"))) ||
                (lower.Contains("steam") && (lower.Contains("update") || lower.Contains("updating") || lower.Contains("cloud"))) ||
                (lower.Contains("updating") && lower.Contains("cyberpunk"));
            if (!matchTitle) return true;

            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            string procName = "";
            try
            {
                using (Process p = Process.GetProcessById((int)pid))
                {
                    procName = p.ProcessName.ToLowerInvariant();
                }
            }
            catch
            {
                return true;
            }
            if (procName.Contains("steam"))
            {
                hits.Add(title + " (pid=" + pid + ")");
            }
            return true;
        }, IntPtr.Zero);
        return hits.ToArray();
    }
}
'@
    Add-Type -TypeDefinition $csharpCode -Language CSharp
}

# ---------------------------------------------------------------------------
# Utility Helpers
# ---------------------------------------------------------------------------
function Get-JsonProp {
    param(
        [object]$Obj,
        [string]$Name,
        [object]$Default = $null
    )
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Normalize-PathKey {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Get-Sha256HexString {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-FileSha256Upper {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($fs)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToUpperInvariant()
    } finally {
        $fs.Dispose()
        $sha.Dispose()
    }
}

function Sanitize-ResourceFileName {
    param([string]$ResourceKey)
    return ($ResourceKey -replace '[^A-Za-z0-9_-]', '_')
}

function Read-JsonFileShared {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxAttempts = 6,
        [int]$BaseDelayMs = 15
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return [pscustomobject]@{ Status = 'Missing'; Value = $null; Error = '' }
    }
    if ($MaxAttempts -lt 1) { $MaxAttempts = 1 }
    if ($BaseDelayMs -lt 0) { $BaseDelayMs = 0 }

    $existedOnEntry = [System.IO.File]::Exists($Path)
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $lastStatus = 'IoError'
    $lastErr = ''
    $parseFailures = 0
    $missingFailures = 0
    $maxTransientSubAttempts = [Math]::Min(3, $MaxAttempts)

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $raw = $null
        $readOk = $false
        $fs = $null
        $sr = $null
        try {
            $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
            $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
            $raw = $sr.ReadToEnd()
            $readOk = $true
        } catch {
            $ex = $_.Exception
            while ($null -ne $ex.InnerException -and (($ex -is [System.Management.Automation.MethodInvocationException]) -or ($ex -is [System.Reflection.TargetInvocationException]))) {
                $ex = $ex.InnerException
            }
            $lastErr = $ex.Message
            if (($ex -is [System.IO.FileNotFoundException]) -or ($ex -is [System.IO.DirectoryNotFoundException])) {
                $lastStatus = 'Missing'
                $missingFailures++
                if ((-not $existedOnEntry) -or ($missingFailures -ge $maxTransientSubAttempts) -or ($attempt -eq $MaxAttempts)) {
                    return [pscustomobject]@{ Status = 'Missing'; Value = $null; Error = $lastErr }
                }
            } elseif (($ex -is [System.IO.IOException]) -or ($ex -is [System.UnauthorizedAccessException])) {
                $lastStatus = 'IoError'
                if ($attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'IoError'; Value = $null; Error = $lastErr }
                }
            } else {
                $lastStatus = 'IoError'
                if ($attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'IoError'; Value = $null; Error = $lastErr }
                }
            }
        } finally {
            if ($null -ne $sr) {
                try { $sr.Dispose() } catch {}
            }
            if ($null -ne $fs) {
                try { $fs.Dispose() } catch {}
            }
        }

        if ($readOk) {
            if ([string]::IsNullOrWhiteSpace($raw)) {
                $parseFailures++
                $lastStatus = 'ParseError'
                $lastErr = 'Empty JSON content'
                if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                    return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                }
            } else {
                try {
                    $parsed = ConvertFrom-Json -InputObject $raw
                    if ($null -eq $parsed) {
                        $parseFailures++
                        $lastStatus = 'ParseError'
                        $lastErr = 'JSON parsed to null'
                        if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                            return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                        }
                    } else {
                        return [pscustomobject]@{ Status = 'Ok'; Value = $parsed; Error = '' }
                    }
                } catch {
                    $parseFailures++
                    $lastStatus = 'ParseError'
                    $lastErr = $_.Exception.Message
                    if ($parseFailures -ge $maxTransientSubAttempts -or $attempt -eq $MaxAttempts) {
                        return [pscustomobject]@{ Status = 'ParseError'; Value = $null; Error = $lastErr }
                    }
                }
            }
        }

        if ($attempt -lt $MaxAttempts -and $BaseDelayMs -gt 0) {
            $delayCap = [Math]::Max(35, $BaseDelayMs)
            $sleepMs = [Math]::Min($delayCap, $BaseDelayMs + (5 * ($attempt - 1)))
            Start-Sleep -Milliseconds $sleepMs
        }
    }

    return [pscustomobject]@{ Status = $lastStatus; Value = $null; Error = $lastErr }
}

function Write-AtomicTextFile {
    param(
        [string]$Path,
        [string]$Content
    )
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($parent) -and -not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $maxAttempts = 8
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $tmp = "{0}.tmp.{1}.{2}" -f $Path, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
        try {
            [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
            if ([System.IO.File]::Exists($Path)) {
                [System.IO.File]::Replace($tmp, $Path, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmp, $Path)
            }
            return
        } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            if ($attempt -eq $maxAttempts) { throw }
            Start-Sleep -Milliseconds (50 * $attempt)
        } finally {
            if ([System.IO.File]::Exists($tmp)) {
                try { [System.IO.File]::Delete($tmp) } catch {}
            }
        }
    }
}

function Test-SkipFlag {
    param([string]$FlagName)
    foreach ($item in $NormalizedSkip) {
        if ($item -ieq $FlagName) { return $true }
    }
    return $false
}

function Resolve-ProfileResources {
    param(
        [string]$ProfileName,
        [string]$WorktreeFull
    )
    $wtHash = (Get-Sha256HexString ($WorktreeFull.ToLowerInvariant())).Substring(0, 16)
    $wtKey = "workspace:$wtHash"

    # Global canonical lock order 1..7
    switch ($ProfileName) {
        'offline_verify'       { return @($wtKey) }
        'archive_build'        { return @($wtKey) }
        'blender_headless_cpu' { return @($wtKey) }
        'wkit_export_import'   { return @($wtKey, 'wolvenkit_export') }
        'tts_gpu_gen'          { return @($wtKey, 'gpu_exclusive') }
        'blender_mcp_session'  { return @($wtKey, 'desktop_ui', 'blender_mcp', 'gpu_exclusive') }
        'gitl_live_test'       { return @($wtKey, 'desktop_ui', 'game_runtime', 'gpu_exclusive') }
        'git_backup'           { return @('git_backup_mirror', $wtKey) }
        default                { return $null }
    }
}

function Get-DefaultMinVramMiB {
    param([string]$ProfileName)
    switch ($ProfileName) {
        'gitl_live_test'      { return 4500 }
        'tts_gpu_gen'         { return 4000 }
        'blender_mcp_session' { return 1500 }
        default               { return 0 }
    }
}

# ---------------------------------------------------------------------------
# Broker Paths
# ---------------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($BrokerRoot)) {
    $BrokerRoot = Join-Path $env:LOCALAPPDATA 'cp_broker'
}
$BrokerRootNorm = Normalize-PathKey $BrokerRoot
$LocksDir       = Join-Path $BrokerRootNorm 'locks'
$QueueRootDir   = Join-Path $BrokerRootNorm 'queue'
$HoldersDir     = Join-Path $BrokerRootNorm 'holders'
$StateDir       = Join-Path $BrokerRootNorm 'state'
$SavesDir       = Join-Path $BrokerRootNorm 'saves'
$SaveBackupsDir = Join-Path $SavesDir 'backups'
$PauseFilePath  = Join-Path $BrokerRootNorm 'HUMAN_PAUSE'
$ManagedGamePath = Join-Path $StateDir 'managed_game.json'
$HumanActivityPath = Join-Path $StateDir 'human_activity.json'
$LastManagedExitPath = Join-Path $StateDir 'last_managed_exit.json'
$WarmSessionPath = Join-Path $StateDir 'warm_gitl_session.json'
$WarmIpcDir = Join-Path $StateDir 'warm_ipc'
$SaveJournalPath = Join-Path $SavesDir 'active_save_journal.json'
$VanillaVersionPath = Join-Path (Join-Path $BrokerRootNorm 'vanilla_251_cache') 'version.json'

$SavedGamesDirExplicit = -not [string]::IsNullOrWhiteSpace($SavedGamesDir)

# Safe default resolution when caller leaves -GameDir / -SavedGamesDir blank
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    if (-not [string]::IsNullOrWhiteSpace($env:CP2077_DIR) -and [System.IO.Directory]::Exists($env:CP2077_DIR)) {
        $GameDir = $env:CP2077_DIR
    } else {
        $defaultSteamGameDir = 'C:\Program Files (x86)\Steam\steamapps\common\Cyberpunk 2077'
        if ([System.IO.Directory]::Exists($defaultSteamGameDir)) {
            $GameDir = $defaultSteamGameDir
        }
    }
}
if ([string]::IsNullOrWhiteSpace($SavedGamesDir) -and -not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
    $defaultSavedGamesDir = Join-Path (Join-Path (Join-Path $env:USERPROFILE 'Saved Games') 'CD Projekt Red') 'Cyberpunk 2077'
    if ([System.IO.Directory]::Exists($defaultSavedGamesDir)) {
        $SavedGamesDir = $defaultSavedGamesDir
    }
}

function Ensure-BrokerDirs {
    foreach ($d in @($BrokerRootNorm, $LocksDir, $QueueRootDir, $HoldersDir, $StateDir, $SavesDir)) {
        if (-not [System.IO.Directory]::Exists($d)) {
            [System.IO.Directory]::CreateDirectory($d) | Out-Null
        }
    }
}

function Get-SaveDirNewestWriteUtcTicks {
    param([string]$DirPath)
    if ([string]::IsNullOrWhiteSpace($DirPath) -or -not [System.IO.Directory]::Exists($DirPath)) {
        return [long]0
    }
    $newest = [long]0
    try {
        $files = [System.IO.Directory]::GetFiles($DirPath, '*', [System.IO.SearchOption]::AllDirectories)
        foreach ($f in $files) {
            try {
                $t = [System.IO.File]::GetLastWriteTimeUtc($f).Ticks
                if ($t -gt $newest) { $newest = $t }
            } catch {}
        }
    } catch {}
    if ($newest -le 0) {
        try {
            $newest = [System.IO.Directory]::GetLastWriteTimeUtc($DirPath).Ticks
        } catch {}
    }
    return $newest
}

function Get-SteamRemotecacheNewestWriteUtcTicks {
    param(
        [string]$OverrideUserdataDir = '',
        [string]$ProcName = 'Cyberpunk2077'
    )
    $searchRoots = New-Object System.Collections.ArrayList
    if (-not [string]::IsNullOrWhiteSpace($OverrideUserdataDir)) {
        if ([System.IO.Directory]::Exists($OverrideUserdataDir)) {
            [void]$searchRoots.Add($OverrideUserdataDir)
        }
    } elseif ($ProcName -ieq 'Cyberpunk2077') {
        $candidates = New-Object System.Collections.ArrayList
        if (-not [string]::IsNullOrWhiteSpace($env:STEAM_USERDATA_DIR)) {
            [void]$candidates.Add($env:STEAM_USERDATA_DIR)
        }
        try {
            $regSteam = Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam' -Name 'SteamPath' -ErrorAction SilentlyContinue
            if ($null -ne $regSteam -and -not [string]::IsNullOrWhiteSpace([string]$regSteam.SteamPath)) {
                [void]$candidates.Add((Join-Path ([string]$regSteam.SteamPath).Replace('/', '\') 'userdata'))
            }
        } catch {}
        [void]$candidates.Add('C:\Program Files (x86)\Steam\userdata')
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($c in $candidates) {
            if ([string]::IsNullOrWhiteSpace($c)) { continue }
            if ([System.IO.Directory]::Exists($c)) {
                $normC = Normalize-PathKey $c
                if ($seen.Add($normC)) {
                    [void]$searchRoots.Add($normC)
                }
            }
        }
    }

    $newest = [long]0
    foreach ($root in $searchRoots) {
        try {
            $userDirs = [System.IO.Directory]::GetDirectories($root)
            foreach ($ud in $userDirs) {
                $vdf = Join-Path (Join-Path $ud '1091500') 'remotecache.vdf'
                if ([System.IO.File]::Exists($vdf)) {
                    try {
                        $t = [System.IO.File]::GetLastWriteTimeUtc($vdf).Ticks
                        if ($t -gt $newest) { $newest = $t }
                    } catch {}
                }
            }
        } catch {}
    }
    return $newest
}

function Write-LastManagedExit {
    param(
        [int]$ManagedPid = 0,
        [long]$StartTimeUtcTicks = 0,
        [string]$RunId = '',
        [long]$ExitUtcTicks = 0,
        [long]$SavesSettledUtcTicks = 0
    )
    $existing = $null
    $exRes = Read-JsonFileShared -Path $LastManagedExitPath
    if ($exRes.Status -eq 'Ok') {
        $existing = $exRes.Value
    }
    $nowTicks = [DateTime]::UtcNow.Ticks
    if ($ManagedPid -le 0 -and $null -ne $existing) { $ManagedPid = [int](Get-JsonProp $existing 'pid' 0) }
    if ($StartTimeUtcTicks -le 0 -and $null -ne $existing) { $StartTimeUtcTicks = [long](Get-JsonProp $existing 'start_time_utc_ticks' 0) }
    if ([string]::IsNullOrWhiteSpace($RunId) -and $null -ne $existing) { $RunId = [string](Get-JsonProp $existing 'run_id' '') }
    if ($ExitUtcTicks -le 0) {
        $prevExit = [long](Get-JsonProp $existing 'exit_utc_ticks' 0)
        $ExitUtcTicks = $(if ($prevExit -gt 0) { $prevExit } else { $nowTicks })
    }
    if ($SavesSettledUtcTicks -le 0) {
        $prevSettle = [long](Get-JsonProp $existing 'saves_settled_utc_ticks' 0)
        $SavesSettledUtcTicks = [Math]::Max($prevSettle, $ExitUtcTicks)
    }

    $rec = [ordered]@{
        schemaVersion           = 1
        pid                     = $ManagedPid
        start_time_utc_ticks    = $StartTimeUtcTicks
        run_id                  = $RunId
        exit_utc_ticks          = $ExitUtcTicks
        saves_settled_utc_ticks = $SavesSettledUtcTicks
    }
    Write-AtomicTextFile -Path $LastManagedExitPath -Content ($rec | ConvertTo-Json -Depth 4)
}

function Test-HumanGameActivity {
    param(
        [switch]$NoWriteWhenIdle
    )
    $managedPid = 0
    $managedTicks = [long]0
    $managedLastAliveTicks = [long]0
    $hasManaged = $false
    $mgRes = Read-JsonFileShared -Path $ManagedGamePath
    $mgIoError = ($mgRes.Status -eq 'IoError')
    if ($mgRes.Status -eq 'Ok') {
        $mg = $mgRes.Value
        $managedPid = [int](Get-JsonProp $mg 'pid' 0)
        $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
        $managedLastAliveTicks = [long](Get-JsonProp $mg 'last_alive_utc_ticks' 0)
        if ($managedPid -gt 0 -and $managedTicks -gt 0) {
            $hasManaged = $true
        }
    }

    $existingActivity = $null
    $haRes = Read-JsonFileShared -Path $HumanActivityPath
    if ($haRes.Status -eq 'Ok') {
        $existingActivity = $haRes.Value
    }

    $lastManagedExit = $null
    $managedSettleTicks = [long]0
    $lmePid = 0
    $lmeTicks = [long]0
    $hasLme = $false
    $lmeRes = Read-JsonFileShared -Path $LastManagedExitPath
    if ($lmeRes.Status -eq 'Ok') {
        $lastManagedExit = $lmeRes.Value
        $exTicks = [long](Get-JsonProp $lastManagedExit 'exit_utc_ticks' 0)
        $stTicks = [long](Get-JsonProp $lastManagedExit 'saves_settled_utc_ticks' 0)
        $managedSettleTicks = [Math]::Max($exTicks, $stTicks)
        $lmePid = [int](Get-JsonProp $lastManagedExit 'pid' 0)
        $lmeTicks = [long](Get-JsonProp $lastManagedExit 'start_time_utc_ticks' 0)
        if ($lmePid -gt 0 -and $lmeTicks -gt 0) {
            $hasLme = $true
        }
    }

    $nowUtc = [DateTime]::UtcNow
    $nowTicks = $nowUtc.Ticks
    $cooldownSecEff = [Math]::Max(0, $CooldownSeconds)
    $cooldownTicks = [long]$cooldownSecEff * 10000000L
    $graceTicks = 50000000L # 5 seconds

    # 1. Live unmanaged process check (direct Cyberpunk2077.exe, zero REDlauncher dependency)
    $runningProcs = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
    $unmanagedPids = New-Object System.Collections.ArrayList
    $indeterminatePids = New-Object System.Collections.ArrayList
    $matchedManagedRunning = $false
    $didRecheck = $false
    $firstUnmPid = 0
    $firstUnmTicks = [long]0
    foreach ($p in $runningProcs) {
        $procId = [int]$p.Id
        $pTicks = [long][CpLockNative]::TryGetProcessCreationTicks($procId)
        if ($pTicks -le 0) {
            try { $pTicks = [long]$p.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
        }
        if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
            ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
            $matchedManagedRunning = $true
            continue
        }
        # Fresh re-check on initial miss to guard startup/teardown swap window
        if (-not $didRecheck) {
            $didRecheck = $true
            $mgRetryAttempts = if ($mgIoError) { 1 } else { 6 }
            $mgRes2 = Read-JsonFileShared -Path $ManagedGamePath -MaxAttempts $mgRetryAttempts
            $mgRes = $mgRes2
            $mgIoError = ($mgRes2.Status -eq 'IoError')
            $managedPid = 0
            $managedTicks = [long]0
            $managedLastAliveTicks = [long]0
            $hasManaged = $false
            if ($mgRes2.Status -eq 'Ok') {
                $mg = $mgRes2.Value
                $managedPid = [int](Get-JsonProp $mg 'pid' 0)
                $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
                $managedLastAliveTicks = [long](Get-JsonProp $mg 'last_alive_utc_ticks' 0)
                if ($managedPid -gt 0 -and $managedTicks -gt 0) {
                    $hasManaged = $true
                }
            }
            $lmeRes2 = Read-JsonFileShared -Path $LastManagedExitPath
            if ($lmeRes2.Status -eq 'Ok') {
                $lastManagedExit = $lmeRes2.Value
                $exTicks = [long](Get-JsonProp $lastManagedExit 'exit_utc_ticks' 0)
                $stTicks = [long](Get-JsonProp $lastManagedExit 'saves_settled_utc_ticks' 0)
                $managedSettleTicks = [Math]::Max($exTicks, $stTicks)
                $lmePid = [int](Get-JsonProp $lastManagedExit 'pid' 0)
                $lmeTicks = [long](Get-JsonProp $lastManagedExit 'start_time_utc_ticks' 0)
                $hasLme = ($lmePid -gt 0 -and $lmeTicks -gt 0)
            } else {
                $lmePid = 0
                $lmeTicks = [long]0
                $hasLme = $false
            }
            if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
                $matchedManagedRunning = $true
                continue
            }
        }
        if ($pTicks -le 0) {
            # Guard dying-process TOCTOU race: wait briefly if PID matches managed/last-exit, then verify liveness
            if (($hasManaged -and $procId -eq $managedPid) -or ($hasLme -and $procId -eq $lmePid)) {
                for ($w = 0; $w -lt 5; $w++) {
                    Start-Sleep -Milliseconds 100
                    $deadStep = $false
                    try { $p.Refresh(); if ($p.HasExited) { $deadStep = $true } } catch { $deadStep = $true }
                    if ($deadStep -or $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue) -or ([CpLockNative]::CheckProcessLiveness($procId, 0) -eq 'Dead')) {
                        break
                    }
                    $pTicks = [long][CpLockNative]::TryGetProcessCreationTicks($procId)
                    if ($pTicks -gt 0) { break }
                }
            }
            $isDead = $false
            try { $p.Refresh(); if ($p.HasExited) { $isDead = $true } } catch { $isDead = $true }
            if (-not $isDead -and $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) { $isDead = $true }
            $liveState = [CpLockNative]::CheckProcessLiveness($procId, 0)
            if ($isDead -or $liveState -eq 'Dead') {
                continue
            }
            if ($pTicks -le 0) {
                $pTicks = [long][CpLockNative]::TryGetProcessCreationTicks($procId)
            }
            if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
                $matchedManagedRunning = $true
                continue
            }
            if ($pTicks -le 0 -and $liveState -ne 'AliveAccessDenied') {
                continue
            }
        }
        if ($mgIoError) {
            [void]$indeterminatePids.Add($procId)
            continue
        }
        [void]$unmanagedPids.Add($procId)
        if ($firstUnmPid -eq 0) {
            $firstUnmPid = $procId
            $firstUnmTicks = $pTicks
        }
    }

    if ($unmanagedPids.Count -gt 0) {
        $prevUntil = [long](Get-JsonProp $existingActivity 'cooldown_until_utc_ticks' 0)
        $newUntil = [Math]::Max($prevUntil, $nowTicks + $cooldownTicks)
        $actObj = [ordered]@{
            schemaVersion                    = 1
            last_seen_unmanaged_pid          = $firstUnmPid
            last_seen_unmanaged_start_ticks  = $firstUnmTicks
            last_seen_unmanaged_utc_ticks    = $nowTicks
            last_seen_unmanaged_utc          = $nowUtc.ToString('o')
            cooldown_until_utc_ticks         = $newUntil
            last_source                      = 'process'
        }
        Write-AtomicTextFile -Path $HumanActivityPath -Content ($actObj | ConvertTo-Json -Depth 4)
        $remSec = [Math]::Round([Math]::Max(0.0, ($newUntil - $nowTicks) / 10000000.0), 2)
        return [pscustomobject]@{
            Blocked              = $true
            Reason               = ("Unmanaged / human-owned process '{0}' (PID {1}) is running. Refusing to interfere." -f $GameProcessName, ($unmanagedPids -join ','))
            UnmanagedRunning     = $true
            UnmanagedPids        = [int[]]@($unmanagedPids)
            CooldownActive       = ($cooldownTicks -gt 0)
            CooldownRemainingSec = $remSec
            HumanActivity        = $actObj
        }
    }

    if ($indeterminatePids.Count -gt 0) {
        return [pscustomobject]@{
            Blocked              = $true
            Reason               = ("Cannot verify ownership of running process '{0}' (PID {1}): managed_game.json remained unreadable ({2}). Failing closed without stamping human_activity.json." -f $GameProcessName, ($indeterminatePids -join ','), $mgRes.Error)
            UnmanagedRunning     = $false
            UnmanagedPids        = [int[]]@()
            CooldownActive       = $false
            CooldownRemainingSec = 0.0
            HumanActivity        = $existingActivity
        }
    }

    # 2. Recorded cooldown check
    $recUntil = [long](Get-JsonProp $existingActivity 'cooldown_until_utc_ticks' 0)
    if ($recUntil -gt $nowTicks) {
        $remSec = [Math]::Round(($recUntil - $nowTicks) / 10000000.0, 2)
        $src = [string](Get-JsonProp $existingActivity 'last_source' 'unknown')
        return [pscustomobject]@{
            Blocked              = $true
            Reason               = ("Post-exit human game cooldown active ({0:N1}s remaining, source={1})." -f $remSec, $src)
            UnmanagedRunning     = $false
            UnmanagedPids        = [int[]]@()
            CooldownActive       = $true
            CooldownRemainingSec = $remSec
            HumanActivity        = $existingActivity
        }
    }

    # 3. Zero-daemon fallback (catches unobserved human play that ended < CooldownSeconds ago)
    # Skip while a verified managed game process is actively running (single-instance game).
    if ($cooldownTicks -gt 0 -and (-not $matchedManagedRunning)) {
        $newestSaveTicks = [long]0
        if (($SavedGamesDirExplicit -or ($GameProcessName -ieq 'Cyberpunk2077')) -and -not [string]::IsNullOrWhiteSpace($SavedGamesDir) -and [System.IO.Directory]::Exists($SavedGamesDir)) {
            try {
                foreach ($sd in @(Get-ChildItem -LiteralPath $SavedGamesDir -Directory -ErrorAction SilentlyContinue)) {
                    if ($sd.Name -match '^ManualSave-9\d\d$') { continue }
                    $t = Get-SaveDirNewestWriteUtcTicks $sd.FullName
                    if ($t -gt $newestSaveTicks) { $newestSaveTicks = $t }
                }
                foreach ($gf in @(Get-ChildItem -LiteralPath $SavedGamesDir -Filter 'user.gls*' -File -ErrorAction SilentlyContinue)) {
                    $t = $gf.LastWriteTimeUtc.Ticks
                    if ($t -gt $newestSaveTicks) { $newestSaveTicks = $t }
                }
            } catch {}
        }

        $newestVdfTicks = Get-SteamRemotecacheNewestWriteUtcTicks -OverrideUserdataDir $SteamUserdataDir -ProcName $GameProcessName

        $bestTicks = $newestSaveTicks
        $bestSource = 'saved_games_mtime'
        if ($newestVdfTicks -gt $bestTicks) {
            $bestTicks = $newestVdfTicks
            $bestSource = 'steam_remotecache_mtime'
        }

        if ($bestTicks -gt 0 -and ($nowTicks - $bestTicks) -lt $cooldownTicks -and $bestTicks -le ($nowTicks + $graceTicks)) {
            $effectiveManagedTicks = [Math]::Max($managedSettleTicks, $managedLastAliveTicks)
            $attributableToManaged = ($effectiveManagedTicks -gt 0 -and $bestTicks -le ($effectiveManagedTicks + $graceTicks))
            if (-not $attributableToManaged) {
                $fbUntil = $bestTicks + $cooldownTicks
                if ($fbUntil -gt $nowTicks) {
                    $actObj = [ordered]@{
                        schemaVersion                    = 1
                        last_seen_unmanaged_pid          = [int](Get-JsonProp $existingActivity 'last_seen_unmanaged_pid' 0)
                        last_seen_unmanaged_start_ticks  = [long](Get-JsonProp $existingActivity 'last_seen_unmanaged_start_ticks' 0)
                        last_seen_unmanaged_utc_ticks    = $bestTicks
                        last_seen_unmanaged_utc          = (New-Object DateTime($bestTicks, [DateTimeKind]::Utc)).ToString('o')
                        cooldown_until_utc_ticks         = $fbUntil
                        last_source                      = $bestSource
                    }
                    if (-not $NoWriteWhenIdle) {
                        Write-AtomicTextFile -Path $HumanActivityPath -Content ($actObj | ConvertTo-Json -Depth 4)
                    }
                    $remSec = [Math]::Round(($fbUntil - $nowTicks) / 10000000.0, 2)
                    return [pscustomobject]@{
                        Blocked              = $true
                        Reason               = ("Post-exit human game cooldown active ({0:N1}s remaining, source={1})." -f $remSec, $bestSource)
                        UnmanagedRunning     = $false
                        UnmanagedPids        = [int[]]@()
                        CooldownActive       = $true
                        CooldownRemainingSec = $remSec
                        HumanActivity        = $actObj
                    }
                }
            }
        }
    }

    return [pscustomobject]@{
        Blocked              = $false
        Reason               = ''
        UnmanagedRunning     = $false
        UnmanagedPids        = [int[]]@()
        CooldownActive       = $false
        CooldownRemainingSec = 0.0
        HumanActivity        = $existingActivity
    }
}

# ---------------------------------------------------------------------------
# Verbs: pause / resume / status
# ---------------------------------------------------------------------------
if ($Verb -eq 'pause') {
    Ensure-BrokerDirs
    $payload = [ordered]@{
        paused_utc = [DateTime]::UtcNow.ToString('o')
        pid        = $PID
        reason     = $(if ([string]::IsNullOrWhiteSpace($Reason)) { 'Human pause active' } else { $Reason })
    }
    Write-AtomicTextFile -Path $PauseFilePath -Content ($payload | ConvertTo-Json -Depth 4)
    Write-Output "HUMAN_PAUSE set: $PauseFilePath"
    exit 0
}

if ($Verb -eq 'resume') {
    if ([System.IO.File]::Exists($PauseFilePath)) {
        [System.IO.File]::Delete($PauseFilePath)
    }
    Write-Output "HUMAN_PAUSE cleared."
    exit 0
}

if ($Verb -eq 'status') {
    $pauseInfo = $null
    $pauseRes = Read-JsonFileShared -Path $PauseFilePath
    if ($pauseRes.Status -eq 'Ok') {
        $pauseInfo = $pauseRes.Value
    } elseif ($pauseRes.Status -ne 'Missing') {
        $rawPause = ''
        try { $rawPause = Get-Content -LiteralPath $PauseFilePath -Raw -Encoding UTF8 } catch {}
        $pauseInfo = [pscustomobject]@{ raw = $rawPause }
    }

    $holdersList = New-Object System.Collections.ArrayList
    if ([System.IO.Directory]::Exists($HoldersDir)) {
        $holderFiles = Get-ChildItem -Path $HoldersDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name
        foreach ($hf in $holderFiles) {
            $hRes = Read-JsonFileShared -Path $hf.FullName
            if ($hRes.Status -eq 'Missing') {
                continue
            }
            if ($hRes.Status -eq 'Ok') {
                $obj = $hRes.Value
                $hPid = [int](Get-JsonProp $obj 'pid' 0)
                $hTicks = [long](Get-JsonProp $obj 'creation_ticks' 0)
                $liveness = [CpLockNative]::CheckProcessLiveness($hPid, $hTicks)
                $isStale = ($liveness -eq 'Dead' -or $liveness -eq 'Reused')
                $entry = [ordered]@{
                    resource       = [System.IO.Path]::GetFileNameWithoutExtension($hf.Name)
                    profile        = (Get-JsonProp $obj 'profile' '')
                    worktree       = (Get-JsonProp $obj 'worktree' '')
                    pid            = $hPid
                    creation_ticks = $hTicks
                    started_utc    = (Get-JsonProp $obj 'started_utc' '')
                    cmd_summary    = (Get-JsonProp $obj 'cmd_summary' '')
                    liveness       = $liveness
                    stale          = $isStale
                }
                [void]$holdersList.Add($entry)
            } else {
                [void]$holdersList.Add([ordered]@{
                    resource = [System.IO.Path]::GetFileNameWithoutExtension($hf.Name)
                    stale    = $true
                    error    = $hRes.Error
                })
            }
        }
    }

    $queueMap = [ordered]@{}
    if ([System.IO.Directory]::Exists($QueueRootDir)) {
        $qDirs = Get-ChildItem -Path $QueueRootDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name
        foreach ($qd in $qDirs) {
            $tickets = Get-ChildItem -Path $qd.FullName -Filter '*.ticket' -File -ErrorAction SilentlyContinue | Sort-Object Name
            $liveTickets = New-Object System.Collections.ArrayList
            foreach ($tf in $tickets) {
                $parts = ([System.IO.Path]::GetFileNameWithoutExtension($tf.Name)) -split '_'
                $tPid = 0
                $tTicks = [long]0
                if ($parts.Length -ge 3) {
                    [void][int]::TryParse($parts[1], [ref]$tPid)
                    [void][long]::TryParse($parts[2], [ref]$tTicks)
                }
                $lv = [CpLockNative]::CheckProcessLiveness($tPid, $tTicks)
                [void]$liveTickets.Add([ordered]@{
                    ticket   = $tf.Name
                    pid      = $tPid
                    liveness = $lv
                    stale    = ($lv -eq 'Dead' -or $lv -eq 'Reused')
                })
            }
            if ($liveTickets.Count -gt 0) {
                $queueMap[$qd.Name] = @($liveTickets)
            }
        }
    }

    $mgStRes = Read-JsonFileShared -Path $ManagedGamePath
    $managedGame = if ($mgStRes.Status -eq 'Ok') { $mgStRes.Value } else { $null }

    $sjStRes = Read-JsonFileShared -Path $SaveJournalPath
    $saveJournal = if ($sjStRes.Status -eq 'Ok') { $sjStRes.Value } else { $null }

    $wsStRes = Read-JsonFileShared -Path $WarmSessionPath
    $warmSession = if ($wsStRes.Status -eq 'Ok') { $wsStRes.Value } else { $null }

    $humanCheck = Test-HumanGameActivity -NoWriteWhenIdle

    $statusObj = [ordered]@{
        broker_root                  = $BrokerRootNorm
        human_pause                  = ([System.IO.File]::Exists($PauseFilePath))
        human_pause_info             = $pauseInfo
        unmanaged_game_running       = [bool]$humanCheck.UnmanagedRunning
        unmanaged_game_pids          = @($humanCheck.UnmanagedPids)
        human_cooldown_active        = [bool]$humanCheck.CooldownActive
        human_cooldown_remaining_sec = [double]$humanCheck.CooldownRemainingSec
        human_activity               = $humanCheck.HumanActivity
        holders                      = @($holdersList)
        queue                        = $queueMap
        managed_game                 = $managedGame
        warm_gitl_session            = $warmSession
        active_save_journal          = $saveJournal
    }

    if ($Json) {
        Write-Output ($statusObj | ConvertTo-Json -Depth 8)
    } else {
        Write-Output ("BrokerRoot:    {0}" -f $BrokerRootNorm)
        Write-Output ("HUMAN_PAUSE:   {0}" -f $statusObj.human_pause)
        Write-Output ("UnmanagedGame: {0}{1}" -f $statusObj.unmanaged_game_running, $(if ($statusObj.unmanaged_game_pids.Count -gt 0) { " (pids=$($statusObj.unmanaged_game_pids -join ','))" } else { '' }))
        Write-Output ("HumanCooldown: {0}{1}" -f $statusObj.human_cooldown_active, $(if ($statusObj.human_cooldown_active) { " ({0:N1}s remaining)" -f $statusObj.human_cooldown_remaining_sec } else { '' }))
        Write-Output ("Holders:       {0}" -f $holdersList.Count)
        foreach ($h in $holdersList) {
            Write-Output ("  - {0} pid={1} profile={2} stale={3}" -f $h.resource, $h.pid, $h.profile, $h.stale)
        }
        Write-Output ("Queues:        {0} resource(s) with tickets" -f $queueMap.Keys.Count)
        Write-Output ("ManagedGame:   {0}" -f ($null -ne $managedGame))
        Write-Output ("SaveJournal:   {0}" -f ($null -ne $saveJournal))
    }
    exit 0
}

# ---------------------------------------------------------------------------
# Pre-Acquire Reconciler & Safety Gates
# ---------------------------------------------------------------------------
function Invoke-PruneSaveBackups {
    param(
        [string]$BackupsDir,
        [string]$JournalPath = '',
        [int]$KeepCount = 8
    )
    if ([string]::IsNullOrWhiteSpace($BackupsDir) -or -not [System.IO.Directory]::Exists($BackupsDir)) {
        return 0
    }
    if ($KeepCount -lt 0) {
        $KeepCount = 0
    }

    $protectedZipNorm = ''
    if (-not [string]::IsNullOrWhiteSpace($JournalPath)) {
        $jPruneRes = Read-JsonFileShared -Path $JournalPath
        if ($jPruneRes.Status -eq 'Ok') {
            $bProp = $jPruneRes.Value.PSObject.Properties['backupZipPath']
            if ($null -ne $bProp -and -not [string]::IsNullOrWhiteSpace([string]$bProp.Value)) {
                $protectedZipNorm = [System.IO.Path]::GetFullPath([string]$bProp.Value)
            }
        } elseif ($jPruneRes.Status -ne 'Missing') {
            # Fail safe: unreadable or corrupt active journal -> skip pruning
            return 0
        }
    }

    $zips = @(Get-ChildItem -LiteralPath $BackupsDir -Filter '*.zip' -File -ErrorAction SilentlyContinue | Sort-Object -Property @(
        @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true },
        @{ Expression = { $_.Name }; Descending = $true }
    ))
    if ($zips.Count -le $KeepCount) {
        return 0
    }

    $deleted = 0
    for ($i = $KeepCount; $i -lt $zips.Count; $i++) {
        $zf = $zips[$i]
        $zfNorm = [System.IO.Path]::GetFullPath($zf.FullName)
        if (-not [string]::IsNullOrEmpty($protectedZipNorm) -and $zfNorm.Equals($protectedZipNorm, [StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        try {
            [System.IO.File]::Delete($zf.FullName)
            $deleted += 1
        } catch {
            # Non-fatal on locked/in-use zip
        }
    }
    return $deleted
}

function Invoke-SaveJournalReplay {
    param(
        [string]$JournalPath,
        [string]$ExpectedSavedGamesDir,
        [string]$BackupsDir = '',
        [int]$KeepCount = 8
    )
    $jReplayRes = Read-JsonFileShared -Path $JournalPath
    if ($jReplayRes.Status -eq 'Missing') {
        return 0
    }
    if ([string]::IsNullOrWhiteSpace($ExpectedSavedGamesDir)) {
        [Console]::Error.WriteLine("Save journal present but -SavedGamesDir was not provided or default Saved Games dir was not found (fail-closed).")
        return 23
    }
    if ($jReplayRes.Status -ne 'Ok') {
        [Console]::Error.WriteLine("Failed to read save journal JSON ($($jReplayRes.Status)): $($jReplayRes.Error)")
        return 23
    }
    $journal = $jReplayRes.Value

    $schemaVersion = [int](Get-JsonProp $journal 'schemaVersion' 0)
    if ($schemaVersion -ne 1) {
        [Console]::Error.WriteLine("Unsupported save journal schemaVersion '$schemaVersion' (expected 1).")
        return 23
    }

    $normExpected = Normalize-PathKey $ExpectedSavedGamesDir
    $journalSavedDir = [string](Get-JsonProp $journal 'savedGamesDir' '')
    if ([string]::IsNullOrWhiteSpace($journalSavedDir)) {
        [Console]::Error.WriteLine("Save journal missing savedGamesDir (fail-closed).")
        return 23
    }
    $normJournalSaved = Normalize-PathKey $journalSavedDir
    if (-not $normJournalSaved.Equals($normExpected, [StringComparison]::OrdinalIgnoreCase)) {
        [Console]::Error.WriteLine("Save journal savedGamesDir mismatch: journal='$normJournalSaved' vs expected='$normExpected' (fail-closed).")
        return 23
    }

    $stagedSlotDir = [string](Get-JsonProp $journal 'stagedSlotDir' '')
    $allStagedDirs = New-Object System.Collections.Generic.List[string]
    $stagedSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if (-not [string]::IsNullOrWhiteSpace($stagedSlotDir)) {
        $normStaged = Normalize-PathKey $stagedSlotDir
        $stagedParent = Normalize-PathKey ([System.IO.Path]::GetDirectoryName($normStaged))
        $stagedLeaf = [System.IO.Path]::GetFileName($normStaged)
        if (-not $stagedParent.Equals($normExpected, [StringComparison]::OrdinalIgnoreCase) -or ($stagedLeaf -notmatch '^ManualSave-9\d\d$')) {
            [Console]::Error.WriteLine("Save journal stagedSlotDir '$normStaged' is not a direct ManualSave-9xx child of '$normExpected' (fail-closed).")
            return 23
        }
        if ($stagedSeen.Add($normStaged)) { $allStagedDirs.Add($normStaged) | Out-Null }
    }
    $extraStagedRaw = Get-JsonProp $journal 'stagedSlotDirs' $null
    if ($null -ne $extraStagedRaw) {
        foreach ($extraItem in @($extraStagedRaw)) {
            $extraStr = [string]$extraItem
            if ([string]::IsNullOrWhiteSpace($extraStr)) { continue }
            $normExtra = Normalize-PathKey $extraStr
            $extraParent = Normalize-PathKey ([System.IO.Path]::GetDirectoryName($normExtra))
            $extraLeaf = [System.IO.Path]::GetFileName($normExtra)
            if (-not $extraParent.Equals($normExpected, [StringComparison]::OrdinalIgnoreCase) -or ($extraLeaf -notmatch '^ManualSave-9\d\d$')) {
                [Console]::Error.WriteLine("Save journal stagedSlotDirs entry '$normExtra' is not a direct ManualSave-9xx child of '$normExpected' (fail-closed).")
                return 23
            }
            if ($stagedSeen.Add($normExtra)) { $allStagedDirs.Add($normExtra) | Out-Null }
        }
    }

    $backupZipPath = [string](Get-JsonProp $journal 'backupZipPath' '')
    $preExistingRaw = Get-JsonProp $journal 'preExistingVolatileSaves' @()
    $preExistingSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $preExistingRaw) {
        foreach ($item in $preExistingRaw) {
            if (-not [string]::IsNullOrWhiteSpace([string]$item)) {
                [void]$preExistingSet.Add([string]$item)
            }
        }
    }
    $runStartTicks = [long](Get-JsonProp $journal 'runStartUtcTicks' 0)
    $runMaxEndTicks = [long](Get-JsonProp $journal 'runMaxEndUtcTicks' 0)
    $journalRunId = [string](Get-JsonProp $journal 'runId' '')

    # Human-Save Guard on unwitnessed orphaned journal replay:
    # Refuse volatile save deletion or backup-zip overwrite if any signal indicates human play.
    if ($runStartTicks -gt 0) {
        $haGuardRes = Read-JsonFileShared -Path $HumanActivityPath
        if ($haGuardRes.Status -eq 'Ok') {
            $lastUnmTicks = [long](Get-JsonProp $haGuardRes.Value 'last_seen_unmanaged_utc_ticks' 0)
            if ($lastUnmTicks -ge $runStartTicks) {
                [Console]::Error.WriteLine("HUMAN_SAVE_GUARD: human_activity.json recorded unmanaged session ($lastUnmTicks >= runStartUtcTicks $runStartTicks). Refusing orphaned save-journal replay to protect human saves.")
                return 23
            }
        } elseif ($haGuardRes.Status -ne 'Missing') {
            [Console]::Error.WriteLine("HUMAN_SAVE_GUARD: failed to read human_activity.json ($($haGuardRes.Status), fail-closed): $($haGuardRes.Error)")
            return 23
        }

        $matchedManagedExitTicks = [long]0
        if (-not [string]::IsNullOrWhiteSpace($journalRunId)) {
            $lmeGuardRes = Read-JsonFileShared -Path $LastManagedExitPath
            if ($lmeGuardRes.Status -eq 'Ok') {
                $lmeRunId = [string](Get-JsonProp $lmeGuardRes.Value 'run_id' '')
                $lmeExitTicks = [long](Get-JsonProp $lmeGuardRes.Value 'exit_utc_ticks' 0)
                if ($lmeRunId -eq $journalRunId -and $lmeExitTicks -gt 0) {
                    $matchedManagedExitTicks = $lmeExitTicks
                }
            }
        }

        if ([System.IO.Directory]::Exists($normExpected)) {
            $allSaveDirs = @(Get-ChildItem -LiteralPath $normExpected -Directory -ErrorAction SilentlyContinue)
            foreach ($sd in $allSaveDirs) {
                $isStaged = ($sd.Name -match '^ManualSave-9\d\d$')
                if ($isStaged) { continue }
                $isVolatile = ($sd.Name -match '^(AutoSave|QuickSave|PointOfNoReturnSave|EndGameSave)-\d+$')
                $newestTicks = Get-SaveDirNewestWriteUtcTicks $sd.FullName
                if (-not $isVolatile) {
                    if ($newestTicks -gt $runStartTicks) {
                        [Console]::Error.WriteLine("HUMAN_SAVE_GUARD: non-volatile save '$($sd.Name)' modified after runStartUtcTicks ($newestTicks > $runStartTicks). Refusing orphaned save-journal replay.")
                        return 23
                    }
                } else {
                    if ($runMaxEndTicks -gt 0 -and $newestTicks -gt $runMaxEndTicks) {
                        [Console]::Error.WriteLine("HUMAN_SAVE_GUARD: volatile save '$($sd.Name)' modified after runMaxEndUtcTicks ($newestTicks > $runMaxEndTicks). Refusing orphaned save-journal replay.")
                        return 23
                    }
                    if ($matchedManagedExitTicks -gt 0 -and $newestTicks -gt ($matchedManagedExitTicks + 50000000L)) {
                        [Console]::Error.WriteLine("HUMAN_SAVE_GUARD: volatile save '$($sd.Name)' modified >5s after managed exit ($newestTicks > $matchedManagedExitTicks). Refusing orphaned save-journal replay.")
                        return 23
                    }
                }
            }
        }
    }

    $tempRestoreDir = ''
    try {
        # Step 1: Extract and validate backup zip BEFORE deleting anything in savedGamesDir
        if (-not [string]::IsNullOrWhiteSpace($backupZipPath)) {
            if (-not [System.IO.File]::Exists($backupZipPath)) {
                [Console]::Error.WriteLine("Save journal backupZipPath not found: $backupZipPath")
                return 23
            }

            Add-Type -AssemblyName System.IO.Compression
            Add-Type -AssemblyName System.IO.Compression.FileSystem

            $tempRestoreDir = Join-Path $env:TEMP ("cp_lock_restore_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8)))
            [System.IO.Directory]::CreateDirectory($tempRestoreDir) | Out-Null
            $tempRootPrefix = (Normalize-PathKey $tempRestoreDir) + '\'
            $savedRootPrefix = $normExpected + '\'

            $extractedFiles = 0
            $zip = [System.IO.Compression.ZipFile]::OpenRead($backupZipPath)
            try {
                foreach ($entry in $zip.Entries) {
                    $entryName = $entry.FullName
                    if ([string]::IsNullOrEmpty($entryName)) { continue }
                    if ([System.IO.Path]::IsPathRooted($entryName) -or $entryName.Contains(':')) {
                        [Console]::Error.WriteLine("Zip-slip rejected (rooted/drive path): $entryName")
                        return 23
                    }
                    $relNorm = $entryName.Replace('/', '\')
                    $destTemp = [System.IO.Path]::GetFullPath((Join-Path $tempRestoreDir $relNorm))
                    if (-not $destTemp.StartsWith($tempRootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                        [Console]::Error.WriteLine("Zip-slip rejected (escapes temp root): $entryName")
                        return 23
                    }
                    $destFinal = [System.IO.Path]::GetFullPath((Join-Path $normExpected $relNorm))
                    if (-not $destFinal.StartsWith($savedRootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                        [Console]::Error.WriteLine("Zip-slip rejected (escapes savedGamesDir): $entryName")
                        return 23
                    }

                    if ($entryName.EndsWith('/') -or $entryName.EndsWith('\')) {
                        [System.IO.Directory]::CreateDirectory($destTemp) | Out-Null
                    } else {
                        $destParent = [System.IO.Path]::GetDirectoryName($destTemp)
                        if (-not [System.IO.Directory]::Exists($destParent)) {
                            [System.IO.Directory]::CreateDirectory($destParent) | Out-Null
                        }
                        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destTemp, $true)
                        $fi = New-Object System.IO.FileInfo($destTemp)
                        if ($fi.Length -ne $entry.Length) {
                            [Console]::Error.WriteLine("Extracted file size mismatch for $entryName")
                            return 23
                        }
                        $extractedFiles++
                    }
                }
            } finally {
                $zip.Dispose()
            }

            if ($extractedFiles -le 0) {
                [Console]::Error.WriteLine("Backup zip contained 0 files (fail-closed).")
                return 23
            }
        }

        # Step 2: Validation passed. Remove staged slot(s) and post-run volatile saves.
        foreach ($sdStaged in $allStagedDirs) {
            if (-not [string]::IsNullOrEmpty($sdStaged) -and [System.IO.Directory]::Exists($sdStaged)) {
                Remove-Item -LiteralPath $sdStaged -Recurse -Force
            }
        }

        if ([System.IO.Directory]::Exists($normExpected)) {
            $saveDirs = Get-ChildItem -LiteralPath $normExpected -Directory -ErrorAction SilentlyContinue
            foreach ($sd in $saveDirs) {
                if ($sd.Name -match '^(AutoSave|QuickSave|PointOfNoReturnSave|EndGameSave)-\d+$') {
                    if (-not $preExistingSet.Contains($sd.Name)) {
                        $sdNewestTicks = Get-SaveDirNewestWriteUtcTicks $sd.FullName
                        if ($runStartTicks -le 0 -or $sdNewestTicks -ge $runStartTicks) {
                            Remove-Item -LiteralPath $sd.FullName -Recurse -Force
                        }
                    }
                }
            }
        }

        # Step 3: Swap verified restored items into savedGamesDir
        if (-not [string]::IsNullOrEmpty($tempRestoreDir) -and [System.IO.Directory]::Exists($tempRestoreDir)) {
            $restoredItems = Get-ChildItem -LiteralPath $tempRestoreDir -Force
            foreach ($item in $restoredItems) {
                $targetPath = Join-Path $normExpected $item.Name
                if ([System.IO.Directory]::Exists($targetPath)) {
                    Remove-Item -LiteralPath $targetPath -Recurse -Force
                } elseif ([System.IO.File]::Exists($targetPath)) {
                    [System.IO.File]::Delete($targetPath)
                }
                Copy-Item -LiteralPath $item.FullName -Destination $targetPath -Recurse -Force
            }
        }

        # Step 4: Remove journal once replay is complete, record settle timestamp, then rotate old backup zips
        if ([System.IO.File]::Exists($JournalPath)) {
            [System.IO.File]::Delete($JournalPath)
        }
        $settledTicks = [DateTime]::UtcNow.Ticks
        Write-LastManagedExit -RunId $journalRunId -SavesSettledUtcTicks $settledTicks
        if (-not [string]::IsNullOrWhiteSpace($BackupsDir)) {
            $null = Invoke-PruneSaveBackups -BackupsDir $BackupsDir -JournalPath $JournalPath -KeepCount $KeepCount
        }
        return 0
    } finally {
        if (-not [string]::IsNullOrEmpty($tempRestoreDir) -and [System.IO.Directory]::Exists($tempRestoreDir)) {
            try { Remove-Item -LiteralPath $tempRestoreDir -Recurse -Force } catch {}
        }
    }
}

function Invoke-PreAcquireReconcile {
    param(
        [string[]]$Resources,
        [string]$ProfileName
    )
    if ([System.IO.File]::Exists($PauseFilePath)) {
        [Console]::Error.WriteLine("Blocked by HUMAN_PAUSE: $PauseFilePath")
        return 20
    }

    $hasGameRuntime = ($Resources -contains 'game_runtime')
    $hasDesktopUi   = ($Resources -contains 'desktop_ui')
    $hasGpu         = ($Resources -contains 'gpu_exclusive')

    # Unmanaged human game + 30s post-exit cooldown guard applies to game_runtime, desktop_ui, and gpu_exclusive
    # (never bypassed by -Skip Reconcile).
    if ($hasGameRuntime -or $hasDesktopUi -or $hasGpu) {
        $haRec = Test-HumanGameActivity
        if ($haRec.Blocked) {
            [Console]::Error.WriteLine($haRec.Reason)
            return 21
        }
    }

    if ($hasGameRuntime -and -not (Test-SkipFlag 'Reconcile')) {
        $managedPid = 0
        $managedTicks = [long]0
        $managedRunId = ''
        $hasManaged = $false
        $mgRecRes = Read-JsonFileShared -Path $ManagedGamePath
        $mgRecIoError = ($mgRecRes.Status -eq 'IoError')
        if ($mgRecRes.Status -eq 'Ok') {
            $mg = $mgRecRes.Value
            $managedPid = [int](Get-JsonProp $mg 'pid' 0)
            $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
            $managedRunId = [string](Get-JsonProp $mg 'run_id' '')
            if ($managedPid -gt 0 -and $managedTicks -gt 0) {
                $hasManaged = $true
            }
        }

        $runningProcs = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
        $matchedManaged = @()
        $didRecheckRec = $false
        foreach ($p in $runningProcs) {
            $pTicks = [CpLockNative]::TryGetProcessCreationTicks($p.Id)
            if (-not ($hasManaged -and $p.Id -eq $managedPid -and $pTicks -eq $managedTicks) -and -not $didRecheckRec) {
                $didRecheckRec = $true
                $mgRecAttempts = if ($mgRecIoError) { 1 } else { 6 }
                $mgRecRes2 = Read-JsonFileShared -Path $ManagedGamePath -MaxAttempts $mgRecAttempts
                $mgRecRes = $mgRecRes2
                $mgRecIoError = ($mgRecRes2.Status -eq 'IoError')
                $managedPid = 0
                $managedTicks = [long]0
                $managedRunId = ''
                $hasManaged = $false
                if ($mgRecRes2.Status -eq 'Ok') {
                    $mg = $mgRecRes2.Value
                    $managedPid = [int](Get-JsonProp $mg 'pid' 0)
                    $managedTicks = [long](Get-JsonProp $mg 'start_time_utc_ticks' 0)
                    $managedRunId = [string](Get-JsonProp $mg 'run_id' '')
                    if ($managedPid -gt 0 -and $managedTicks -gt 0) {
                        $hasManaged = $true
                    }
                }
            }
            if ($hasManaged -and $p.Id -eq $managedPid -and $pTicks -eq $managedTicks) {
                $matchedManaged += $p
            } else {
                if ($mgRecIoError) {
                    [Console]::Error.WriteLine("Cannot verify ownership of running process '$GameProcessName' (PID $($p.Id)): managed_game.json remained unreadable ($($mgRecRes.Error)). Refusing to interfere.")
                } else {
                    [Console]::Error.WriteLine("Unmanaged / human-owned process '$GameProcessName' (PID $($p.Id)) is running. Refusing to interfere.")
                }
                return 21
            }
        }

        $hadManagedGameFile = [System.IO.File]::Exists($ManagedGamePath)
        if ($matchedManaged.Count -gt 0) {
            [void][CpLockNative]::TerminateExactProcess($managedPid, $managedTicks, 5000)
        }
        if ($hadManagedGameFile) {
            if ($GameProcessName -ieq 'Cyberpunk2077') {
                foreach ($repName in @('REDEngineErrorReporter', 'CrashReporter')) {
                    $reps = @(Get-Process -Name $repName -ErrorAction SilentlyContinue)
                    foreach ($rp in $reps) {
                        try { Stop-Process -Id $rp.Id -Force -ErrorAction SilentlyContinue } catch {}
                    }
                }
            }
            # Write last_managed_exit.json BEFORE deleting managed_game.json (race-free attribution)
            $nowExitTicks = [DateTime]::UtcNow.Ticks
            Write-LastManagedExit -ManagedPid $managedPid -StartTimeUtcTicks $managedTicks -RunId $managedRunId -ExitUtcTicks $nowExitTicks -SavesSettledUtcTicks $nowExitTicks
            if ([System.IO.File]::Exists($ManagedGamePath)) {
                [System.IO.File]::Delete($ManagedGamePath)
            }
        }

        # Confirm 0 running game procs before save replay
        $remaining = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
        if ($remaining.Count -gt 0) {
            [Console]::Error.WriteLine("Game process '$GameProcessName' still running after orphan cleanup.")
            return 21
        }

        $replayRc = Invoke-SaveJournalReplay -JournalPath $SaveJournalPath -ExpectedSavedGamesDir $SavedGamesDir -BackupsDir $SaveBackupsDir -KeepCount $KeepBackupZips
        if ($replayRc -ne 0) {
            return $replayRc
        }

        # Check if a warm GITL session server is still live before purging warm IPC / Edgerunners207*Dev
        $warmServerLive = $false
        $wsRecRes = Read-JsonFileShared -Path $WarmSessionPath
        if ($wsRecRes.Status -eq 'Ok') {
            $wsObj = $wsRecRes.Value
            $wsPid = [int](Get-JsonProp $wsObj 'serverPid' 0)
            $wsTicks = [long](Get-JsonProp $wsObj 'serverStartUtcTicks' 0)
            if ($wsPid -gt 0) {
                $wsLv = [CpLockNative]::CheckProcessLiveness($wsPid, $wsTicks)
                if ($wsLv -eq 'Alive' -or $wsLv -eq 'AliveAccessDenied') {
                    $warmServerLive = $true
                }
            }
        } elseif ($wsRecRes.Status -eq 'IoError') {
            $warmServerLive = $true
        }

        if (-not $warmServerLive) {
            if ([System.IO.File]::Exists($WarmSessionPath)) {
                try { [System.IO.File]::Delete($WarmSessionPath) } catch {}
            }
            if ([System.IO.Directory]::Exists($WarmIpcDir)) {
                foreach ($wf in @(Get-ChildItem -LiteralPath $WarmIpcDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
                    try { [System.IO.File]::Delete($wf.FullName) } catch {}
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($GameDir) -and [System.IO.Directory]::Exists($GameDir)) {
                $cetBaseReconcile = Join-Path (Join-Path (Join-Path (Join-Path (Normalize-PathKey $GameDir) 'bin') 'x64') 'plugins') 'cyber_engine_tweaks'
                $cetModsReconcile = Join-Path $cetBaseReconcile 'mods'
                if ([System.IO.Directory]::Exists($cetModsReconcile)) {
                    $modsNormRec = Normalize-PathKey $cetModsReconcile
                    foreach ($cd in @(Get-ChildItem -LiteralPath $modsNormRec -Directory -Force -ErrorAction SilentlyContinue)) {
                        if ($cd.Name -notmatch '^Edgerunners207[0-9A-Za-z_]*Dev$') { continue }
                        $cdNorm = Normalize-PathKey $cd.FullName
                        $cdPar  = Normalize-PathKey ([System.IO.Path]::GetDirectoryName($cdNorm))
                        if (-not $cdPar.Equals($modsNormRec, [StringComparison]::OrdinalIgnoreCase)) { continue }
                        try {
                            $ca = [System.IO.File]::GetAttributes($cdNorm)
                            if (($ca -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                            Remove-Item -LiteralPath $cdNorm -Recurse -Force -ErrorAction SilentlyContinue
                        } catch {}
                    }
                }
                if ([System.IO.Directory]::Exists($cetBaseReconcile)) {
                    $baseNormRec = Normalize-PathKey $cetBaseReconcile
                    foreach ($sd in @(Get-ChildItem -LiteralPath $baseNormRec -Directory -Force -ErrorAction SilentlyContinue)) {
                        if ($sd.Name -notmatch '^_cpdevkit_introskip_cetstash_') { continue }
                        $sdNorm = Normalize-PathKey $sd.FullName
                        $sdPar  = Normalize-PathKey ([System.IO.Path]::GetDirectoryName($sdNorm))
                        if (-not $sdPar.Equals($baseNormRec, [StringComparison]::OrdinalIgnoreCase)) { continue }
                        try {
                            $sa = [System.IO.File]::GetAttributes($sdNorm)
                            if (($sa -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                            Remove-Item -LiteralPath $sdNorm -Recurse -Force -ErrorAction SilentlyContinue
                        } catch {}
                    }
                }
            }
        }

        # Clean stale CET RPC files only for custom/non-Edgerunners207*Dev harness dirs (preserve db.sqlite3, live_debug.txt, config.json, *.log)
        if (-not [string]::IsNullOrWhiteSpace($CetHarnessDir) -and [System.IO.Directory]::Exists($CetHarnessDir)) {
            foreach ($rpcFile in @('gitl_cmd.json', 'gitl_result.json', 'gitl_req.json', 'gitl_res.json', 'gitl_screenshot_req.json', 'gitl_screenshot_ack.json', 'gitl_input_req.json', 'gitl_input_ack.json')) {
                $fp = Join-Path $CetHarnessDir $rpcFile
                if ([System.IO.File]::Exists($fp)) {
                    [System.IO.File]::Delete($fp)
                }
            }
        }
    }

    if ($hasGameRuntime -and -not (Test-SkipFlag 'SteamDialog')) {
        $dialogs = [CpLockNative]::FindSteamConflictWindows()
        if ($null -ne $dialogs -and $dialogs.Length -gt 0) {
            [Console]::Error.WriteLine("Steam conflict/update dialog detected: $($dialogs -join '; ')")
            return 23
        }
    }

    if ($hasGameRuntime -and -not (Test-SkipFlag 'Version')) {
        if ([string]::IsNullOrWhiteSpace($GameDir) -or -not [System.IO.File]::Exists($VanillaVersionPath)) {
            [Console]::Error.WriteLine("Patch 2.51 version check failed: missing -GameDir (or `$env:CP2077_DIR) or $VanillaVersionPath")
            return 23
        }
        $verRes = Read-JsonFileShared -Path $VanillaVersionPath
        if ($verRes.Status -ne 'Ok') {
            [Console]::Error.WriteLine("Patch 2.51 version check failed: could not read $VanillaVersionPath ($($verRes.Status)): $($verRes.Error)")
            return 23
        }
        $verObj = $verRes.Value
        $expectedExeHash = [string](Get-JsonProp $verObj 'game_exe_sha256' '')
        $exePath = Join-Path (Join-Path (Join-Path $GameDir 'bin') 'x64') 'Cyberpunk2077.exe'
        if ([string]::IsNullOrWhiteSpace($expectedExeHash) -or -not [System.IO.File]::Exists($exePath)) {
            [Console]::Error.WriteLine("Patch 2.51 version check failed: missing Cyberpunk2077.exe or game_exe_sha256 in version.json")
            return 23
        }
        $actualExeHash = Get-FileSha256Upper $exePath
        if (-not $actualExeHash.Equals($expectedExeHash, [StringComparison]::OrdinalIgnoreCase)) {
            [Console]::Error.WriteLine("Patch 2.51 version mismatch: exe=$actualExeHash expected=$expectedExeHash")
            return 23
        }
    }

    if ($hasDesktopUi -and -not (Test-SkipFlag 'Desktop')) {
        if ($hasGameRuntime) {
            try {
                $gitlCommonPath = Join-Path $PSScriptRoot 'CpGitlCommon.psm1'
                if (-not [System.IO.File]::Exists($gitlCommonPath)) {
                    [Console]::Error.WriteLine("Desktop UIPI probe failed: missing required module $gitlCommonPath")
                    return 23
                }
                if (-not (Get-Command -Name 'Test-CpForegroundUipiBlocked' -ErrorAction SilentlyContinue)) {
                    Import-Module -Name $gitlCommonPath -DisableNameChecking -ErrorAction Stop
                }

                $uipiTestJson = [string]$env:CP_LOCK_TEST_UIPI_FG_JSON
                $uipiRes = $null
                if (-not [string]::IsNullOrWhiteSpace($uipiTestJson)) {
                    $parsedSnap = ConvertFrom-Json -InputObject $uipiTestJson
                    $snapList = @($parsedSnap)
                    $snapIdx = [ref]0
                    $probeSb = {
                        $idx = $snapIdx.Value
                        if ($idx -ge $snapList.Count) { $idx = $snapList.Count - 1 }
                        $snapIdx.Value = $snapIdx.Value + 1
                        return $snapList[$idx]
                    }
                    $uipiRes = Test-CpForegroundUipiBlocked -ConfirmRetryMs 100 -ProbeScript $probeSb
                } else {
                    $uipiRes = Test-CpForegroundUipiBlocked -ConfirmRetryMs 100
                }

                if ($null -ne $uipiRes -and [bool]$uipiRes.IsBlocked) {
                    $fgHex = '0x{0:X}' -f ([int64]$uipiRes.Hwnd.ToInt64())
                    $fgIlHex = if ([int]$uipiRes.IntegrityRid -ge 0) { '0x{0:X}' -f [int]$uipiRes.IntegrityRid } else { 'unknown' }
                    $callerIlHex = if ([int]$uipiRes.CallerIntegrityRid -ge 0) { '0x{0:X}' -f [int]$uipiRes.CallerIntegrityRid } else { 'unknown' }
                    [Console]::Error.WriteLine(("UIPI_FOREGROUND_BLOCKED: foreground window is elevated above caller (pid={0} proc='{1}' class='{2}' title='{3}' hwnd={4} fgElevated={5} fgIL={6} callerElevated={7} callerIL={8} win32Err={9}). Close or minimize the elevated window before launching Cyberpunk 2077." -f $uipiRes.Pid, $uipiRes.ProcessName, $uipiRes.ClassName, $uipiRes.WindowTitle, $fgHex, $uipiRes.IsElevated, $fgIlHex, $uipiRes.CallerIsElevated, $callerIlHex, $uipiRes.Win32Error))
                    return 23
                }
            } catch {
                [Console]::Error.WriteLine("Desktop UIPI probe exception: $($_.Exception.Message)")
                return 23
            }
        }
        if (-not [CpLockNative]::CheckInputDesktop()) {
            [Console]::Error.WriteLine("Desktop probe failed: input desktop or foreground window unavailable.")
            return 23
        }
        try {
            Add-Type -AssemblyName System.Drawing
            Add-Type -AssemblyName System.Windows.Forms
            $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bmp = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
            try {
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try {
                    $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
                } finally {
                    $g.Dispose()
                }
                $nonBlack = $false
                $grid = 8
                for ($gx = 0; $gx -lt $grid -and -not $nonBlack; $gx++) {
                    $sx = [Math]::Min($bmp.Width - 1, [int]((($gx + 0.5) * $bmp.Width) / $grid))
                    for ($gy = 0; $gy -lt $grid; $gy++) {
                        $sy = [Math]::Min($bmp.Height - 1, [int]((($gy + 0.5) * $bmp.Height) / $grid))
                        $px = $bmp.GetPixel($sx, $sy)
                        if ($px.R -ge 10 -or $px.G -ge 10 -or $px.B -ge 10) {
                            $nonBlack = $true
                            break
                        }
                    }
                }
                if (-not $nonBlack) {
                    [Console]::Error.WriteLine("Desktop probe failed: captured 8x8 screen grid sample is all black.")
                    return 23
                }
            } finally {
                $bmp.Dispose()
            }
        } catch {
            [Console]::Error.WriteLine("Desktop probe exception: $($_.Exception.Message)")
            return 23
        }
    }

    if ($hasGpu -and -not (Test-SkipFlag 'Vram')) {
        $minReq = $MinVramMiB
        if ($minReq -lt 0) {
            $minReq = Get-DefaultMinVramMiB $ProfileName
        }
        if ($minReq -gt 0) {
            try {
                $smiOut = & nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>&1
                if ($LASTEXITCODE -ne 0) {
                    [Console]::Error.WriteLine("VRAM probe failed: nvidia-smi exited $LASTEXITCODE")
                    return 23
                }
                $firstLine = (@($smiOut)[0]).ToString().Trim()
                $freeMiB = 0
                if (-not [int]::TryParse($firstLine, [ref]$freeMiB)) {
                    [Console]::Error.WriteLine("VRAM probe failed: could not parse '$firstLine'")
                    return 23
                }
                if ($freeMiB -lt $minReq) {
                    [Console]::Error.WriteLine("VRAM probe failed: free=$freeMiB MiB < required=$minReq MiB")
                    return 23
                }
            } catch {
                [Console]::Error.WriteLine("VRAM probe exception: $($_.Exception.Message)")
                return 23
            }
        }
    }

    return 0
}

# ---------------------------------------------------------------------------
# Validate Parameters for run / hold / reconcile
# ---------------------------------------------------------------------------
Ensure-BrokerDirs
$WorktreeFull = Normalize-PathKey $Worktree

if ($Verb -eq 'reconcile') {
    if ([string]::IsNullOrWhiteSpace($LockProfile)) {
        $LockProfile = 'gitl_live_test'
    }
    if ($AcquireTimeoutSeconds -le 0) {
        $AcquireTimeoutSeconds = 5
    }
}

if ([string]::IsNullOrWhiteSpace($LockProfile)) {
    [Console]::Error.WriteLine("-$Verb requires -LockProfile.")
    exit 2
}

$TargetResources = Resolve-ProfileResources -ProfileName $LockProfile -WorktreeFull $WorktreeFull
if ($null -eq $TargetResources) {
    [Console]::Error.WriteLine("Invalid -LockProfile '$LockProfile'.")
    exit 2
}

if ($Verb -eq 'run' -and ($null -eq $Command -or $Command.Length -eq 0)) {
    [Console]::Error.WriteLine("'run' requires -Command <string[]> or -CommandBase64 <string>.")
    exit 2
}

# Self-deadlock guard for nested cp_lock run inside an active cp_lock lease
$ResourcesToAcquire = New-Object System.Collections.ArrayList
$IsNestedLease = $false
$ExistingHeldCsv = [string]$env:CP_LOCK_HELD_RESOURCES
$ExistingBroker  = [string]$env:CP_LOCK_BROKER_ROOT
if (-not [string]::IsNullOrWhiteSpace($ExistingHeldCsv) -and $ExistingBroker.Equals($BrokerRootNorm, [StringComparison]::OrdinalIgnoreCase)) {
    $heldSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in ($ExistingHeldCsv -split ',')) {
        if (-not [string]::IsNullOrWhiteSpace($r)) { [void]$heldSet.Add($r.Trim()) }
    }
    foreach ($req in $TargetResources) {
        if (-not $heldSet.Contains($req)) {
            [Console]::Error.WriteLine("Nested cp_lock attempted to acquire lock '$req' outside active parent lease [$ExistingHeldCsv]. Refusing to prevent self-deadlock.")
            exit 2
        }
    }
    # All requested locks are already held by parent lease; skip re-acquisition and pre-acquire reconcile.
    $IsNestedLease = $true
} else {
    foreach ($req in $TargetResources) {
        [void]$ResourcesToAcquire.Add($req)
    }
}

# ---------------------------------------------------------------------------
# Hierarchical Deadlock-Free Acquisition + FIFO Queue
# ---------------------------------------------------------------------------
$MyCreationTicks = [CpLockNative]::GetCurrentProcessCreationTicks()
$HeldLocks = New-Object System.Collections.ArrayList   # list of @{ Resource; Sanitized; Stream; HolderPath }
$ActiveTickets = New-Object System.Collections.ArrayList
$PrevHeldEnv = $env:CP_LOCK_HELD_RESOURCES
$PrevBrokerEnv = $env:CP_LOCK_BROKER_ROOT
$PrevMaxRunEnv = $env:CP_LOCK_MAX_RUN_SECONDS

$NeedsHumanGuard = ($TargetResources -contains 'game_runtime') -or ($TargetResources -contains 'desktop_ui') -or ($TargetResources -contains 'gpu_exclusive')

$ExitCode = 0
try {
    $acquireSw = [System.Diagnostics.Stopwatch]::StartNew()
    $cmdSummary = $(if ($Verb -eq 'hold') { 'hold' } else { ($Command -join ' ') })
    if ($cmdSummary.Length -gt 200) { $cmdSummary = $cmdSummary.Substring(0, 200) }

    # Point 1: Pre-queue human game / cooldown check (before creating any .ticket)
    if ($NeedsHumanGuard -and -not $IsNestedLease) {
        if ([System.IO.File]::Exists($PauseFilePath)) {
            [Console]::Error.WriteLine("Blocked by HUMAN_PAUSE: $PauseFilePath")
            $ExitCode = 20
        } else {
            $haPre = Test-HumanGameActivity
            if ($haPre.Blocked) {
                [Console]::Error.WriteLine($haPre.Reason)
                $ExitCode = 21
            }
        }
    }

    if ($ExitCode -eq 0) {
    foreach ($res in $ResourcesToAcquire) {
        if ([System.IO.File]::Exists($PauseFilePath)) {
            [Console]::Error.WriteLine("Blocked by HUMAN_PAUSE: $PauseFilePath")
            $ExitCode = 20
            break
        }
        if ($NeedsHumanGuard) {
            $haBeforeTicket = Test-HumanGameActivity
            if ($haBeforeTicket.Blocked) {
                [Console]::Error.WriteLine($haBeforeTicket.Reason)
                $ExitCode = 21
                break
            }
        }

        $san = Sanitize-ResourceFileName $res
        $resQueueDir = Join-Path $QueueRootDir $san
        if (-not [System.IO.Directory]::Exists($resQueueDir)) {
            [System.IO.Directory]::CreateDirectory($resQueueDir) | Out-Null
        }

        $lockPath = Join-Path $LocksDir ($san + '.lock')
        $holderPath = Join-Path $HoldersDir ($san + '.json')

        $ticketName = "{0:D20}_{1}_{2}_{3}.ticket" -f [DateTime]::UtcNow.Ticks, $PID, $MyCreationTicks, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
        $ticketPath = Join-Path $resQueueDir $ticketName
        Write-AtomicTextFile -Path $ticketPath -Content ("pid=$PID`ncreation_ticks=$MyCreationTicks`nprofile=$LockProfile`n")
        [void]$ActiveTickets.Add($ticketPath)

        $acquiredThis = $false
        while (-not $acquiredThis) {
            if ([System.IO.File]::Exists($PauseFilePath)) {
                [Console]::Error.WriteLine("Blocked by HUMAN_PAUSE while waiting on '$res'.")
                $ExitCode = 20
                break
            }
            if ($NeedsHumanGuard) {
                $haSpin = Test-HumanGameActivity
                if ($haSpin.Blocked) {
                    [Console]::Error.WriteLine($haSpin.Reason)
                    $ExitCode = 21
                    break
                }
            }
            if ($AcquireTimeoutSeconds -gt 0 -and $acquireSw.Elapsed.TotalSeconds -ge $AcquireTimeoutSeconds) {
                [Console]::Error.WriteLine("Acquire timeout (${AcquireTimeoutSeconds}s) waiting on '$res'.")
                $ExitCode = 22
                break
            }

            $allTicketFiles = @([System.IO.Directory]::GetFiles($resQueueDir, '*.ticket'))
            [Array]::Sort($allTicketFiles, [StringComparer]::Ordinal)

            $isHead = $true
            foreach ($tf in $allTicketFiles) {
                $tfName = [System.IO.Path]::GetFileName($tf)
                if ([StringComparer]::Ordinal.Equals($tfName, $ticketName)) {
                    break
                }
                $stem = [System.IO.Path]::GetFileNameWithoutExtension($tfName)
                $parts = $stem -split '_'
                $otherPid = 0
                $otherTicks = [long]0
                if ($parts.Length -ge 3) {
                    [void][int]::TryParse($parts[1], [ref]$otherPid)
                    [void][long]::TryParse($parts[2], [ref]$otherTicks)
                }
                $lv = [CpLockNative]::CheckProcessLiveness($otherPid, $otherTicks)
                if ($lv -eq 'Dead' -or $lv -eq 'Reused') {
                    try { [System.IO.File]::Delete($tf) } catch {}
                    continue
                } else {
                    $isHead = $false
                    break
                }
            }

            if ($isHead) {
                $stream = $null
                try {
                    $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
                } catch [System.IO.IOException] {
                    $stream = $null
                }

                if ($null -ne $stream) {
                    [void]$HeldLocks.Add(@{
                        Resource   = $res
                        Sanitized  = $san
                        Stream     = $stream
                        HolderPath = $holderPath
                    })
                    $holderObj = [ordered]@{
                        profile        = $LockProfile
                        worktree       = $WorktreeFull
                        pid            = $PID
                        creation_ticks = $MyCreationTicks
                        started_utc    = [DateTime]::UtcNow.ToString('o')
                        cmd_summary    = $cmdSummary
                    }
                    Write-AtomicTextFile -Path $holderPath -Content ($holderObj | ConvertTo-Json -Depth 4)
                    try { [System.IO.File]::Delete($ticketPath) } catch {}
                    [void]$ActiveTickets.Remove($ticketPath)
                    $acquiredThis = $true
                    break
                }
            }

            Start-Sleep -Milliseconds ([Math]::Max(25, $PollMs))
        }

        if (-not $acquiredThis) {
            break
        }
    }
    }

    if ($ExitCode -eq 0 -and -not $IsNestedLease) {
        $recRc = Invoke-PreAcquireReconcile -Resources $TargetResources -ProfileName $LockProfile
        if ($recRc -ne 0) {
            $ExitCode = $recRc
        }
    }

    if ($ExitCode -eq 0) {
        if ($Verb -eq 'hold') {
            [Console]::Out.WriteLine('LEASE_ACQUIRED')
            [Console]::Out.Flush()
            while ($true) {
                Start-Sleep -Milliseconds 250
            }
        } elseif ($Verb -eq 'run') {
            $env:CP_LOCK_HELD_RESOURCES = ($TargetResources -join ',')
            $env:CP_LOCK_BROKER_ROOT = $BrokerRootNorm
            if ($MaxRunSeconds -gt 0) {
                $env:CP_LOCK_MAX_RUN_SECONDS = [string]$MaxRunSeconds
            }
            $ExitCode = [CpLockNative]::RunInJobObject($Command, $WorktreeFull, $MaxRunSeconds)
        } elseif ($Verb -eq 'reconcile') {
            $ExitCode = 0
        }
    }
} finally {
    $env:CP_LOCK_HELD_RESOURCES = $PrevHeldEnv
    $env:CP_LOCK_BROKER_ROOT = $PrevBrokerEnv
    $env:CP_LOCK_MAX_RUN_SECONDS = $PrevMaxRunEnv

    # Remove any lingering own tickets
    foreach ($tp in @($ActiveTickets)) {
        if ([System.IO.File]::Exists($tp)) {
            try { [System.IO.File]::Delete($tp) } catch {}
        }
    }

    # Unwind held locks in reverse order: remove own sidecar FIRST, dispose FileStream LAST
    for ($i = $HeldLocks.Count - 1; $i -ge 0; $i--) {
        $entry = $HeldLocks[$i]
        try {
            $curRes = Read-JsonFileShared -Path $entry.HolderPath
            if ($curRes.Status -eq 'Ok') {
                $curObj = $curRes.Value
                $curPid = [int](Get-JsonProp $curObj 'pid' 0)
                $curTicks = [long](Get-JsonProp $curObj 'creation_ticks' 0)
                if ($curPid -eq $PID -and $curTicks -eq $MyCreationTicks) {
                    [System.IO.File]::Delete($entry.HolderPath)
                }
            }
        } catch {}
        try {
            if ($null -ne $entry.Stream) {
                $entry.Stream.Dispose()
            }
        } catch {}
    }
}

exit $ExitCode
