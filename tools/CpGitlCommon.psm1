Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not ('CpGitlNativeV1' -as [type])) {
    $cpGitlNativeCs = @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

public sealed class CpForegroundUipiInfo {
    public bool IsBlocked;
    public IntPtr Hwnd;
    public string WindowTitle;
    public string ClassName;
    public int Pid;
    public string ProcessName;
    public bool IsElevated;
    public int IntegrityRid;
    public bool CallerIsElevated;
    public int CallerIntegrityRid;
    public int Win32Error;
    public string Error;
}

public sealed class CpForegroundRetryResult {
    public bool Succeeded;
    public int Attempts;
    public int RetrySleeps;
    public string Reason;
    public CpForegroundUipiInfo UipiInfo;
}

public static class CpGitlNativeV1 {
    public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    public const uint TOKEN_QUERY = 0x0008;
    public const int TokenElevation = 20;
    public const int TokenIntegrityLevel = 25;
    public const int ERROR_ACCESS_DENIED = 5;
    public const int ERROR_INSUFFICIENT_BUFFER = 122;
    public const int SECURITY_MANDATORY_MEDIUM_RID = 0x2000;
    public const int SECURITY_MANDATORY_HIGH_RID = 0x3000;

    [StructLayout(LayoutKind.Sequential)]
    public struct SID_AND_ATTRIBUTES {
        public IntPtr Sid;
        public uint Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct TOKEN_MANDATORY_LABEL {
        public SID_AND_ATTRIBUTES Label;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
        public long ToTicks() { return ((long)dwHighDateTime << 32) | (uint)dwLowDateTime; }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT {
        public uint type;
        public INPUTUNION u;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT {
        public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT {
        public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo;
    }

    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr SendMessageTimeoutW(IntPtr hWnd, uint Msg, UIntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassNameW(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    public static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("user32.dll")]
    public static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern void SwitchToThisWindow(IntPtr hWnd, bool fAltTab);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetProcessTimes(IntPtr hProcess, out FILETIME lpCreationTime, out FILETIME lpExitTime, out FILETIME lpKernelTime, out FILETIME lpUserTime);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll")]
    public static extern uint GetCurrentProcessId();

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool QueryFullProcessImageNameW(IntPtr hProcess, uint dwFlags, StringBuilder lpExeName, ref uint lpdwSize);

    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool OpenProcessToken(IntPtr ProcessHandle, uint DesiredAccess, out IntPtr TokenHandle);

    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool GetTokenInformation(IntPtr TokenHandle, int TokenInformationClass, IntPtr TokenInformation, uint TokenInformationLength, out uint ReturnLength);

    [DllImport("advapi32.dll")]
    public static extern IntPtr GetSidSubAuthorityCount(IntPtr pSid);

    [DllImport("advapi32.dll")]
    public static extern IntPtr GetSidSubAuthority(IntPtr pSid, uint nSubAuthority);

    public static long TryGetProcessCreationTicks(int pid) {
        if (pid <= 0) return 0;
        IntPtr h = OpenProcess(0x1000, false, (uint)pid);
        if (h == IntPtr.Zero) return 0;
        try {
            FILETIME ct, et, kt, ut;
            if (!GetProcessTimes(h, out ct, out et, out kt, out ut)) return 0;
            return ct.ToTicks();
        } finally {
            CloseHandle(h);
        }
    }

    public static bool IsProcessAliveExact(int pid, long expectedCreationTicks) {
        if (pid <= 0) return false;
        IntPtr h = OpenProcess(0x1000, false, (uint)pid);
        if (h == IntPtr.Zero) {
            int err = Marshal.GetLastWin32Error();
            return (err == 5);
        }
        try {
            uint exitCode;
            if (!GetExitCodeProcess(h, out exitCode) || exitCode != 259u) return false;
            if (expectedCreationTicks > 0) {
                FILETIME ct, et, kt, ut;
                if (!GetProcessTimes(h, out ct, out et, out kt, out ut)) return false;
                if (ct.ToTicks() != expectedCreationTicks) return false;
            }
            return true;
        } finally {
            CloseHandle(h);
        }
    }

    public static bool IsWindowResponsive(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return false;
        const uint WM_NULL = 0x0000;
        const uint SMTO_ABORTIFHUNG = 0x0002;
        UIntPtr res;
        return SendMessageTimeoutW(hWnd, WM_NULL, UIntPtr.Zero, IntPtr.Zero, SMTO_ABORTIFHUNG, 150u, out res) != IntPtr.Zero;
    }

    private static bool TryQueryProcessPrivilege(IntPtr hProcess, out bool isElevated, out int integrityRid, out int win32Error) {
        isElevated = false;
        integrityRid = -1;
        win32Error = 0;
        if (hProcess == IntPtr.Zero) return false;

        IntPtr hToken = IntPtr.Zero;
        if (!OpenProcessToken(hProcess, TOKEN_QUERY, out hToken)) {
            win32Error = Marshal.GetLastWin32Error();
            return false;
        }
        try {
            bool gotAny = false;
            int firstErr = 0;

            uint retLen = 0;
            IntPtr elevBuf = Marshal.AllocHGlobal(4);
            try {
                if (GetTokenInformation(hToken, TokenElevation, elevBuf, 4u, out retLen)) {
                    int elevVal = Marshal.ReadInt32(elevBuf);
                    isElevated = (elevVal != 0);
                    gotAny = true;
                } else {
                    firstErr = Marshal.GetLastWin32Error();
                }
            } finally {
                Marshal.FreeHGlobal(elevBuf);
            }

            uint ilLen = 0;
            GetTokenInformation(hToken, TokenIntegrityLevel, IntPtr.Zero, 0u, out ilLen);
            int ilProbeErr = Marshal.GetLastWin32Error();
            if (ilLen > 0) {
                IntPtr ilBuf = Marshal.AllocHGlobal((int)ilLen);
                try {
                    uint ilRet = 0;
                    if (GetTokenInformation(hToken, TokenIntegrityLevel, ilBuf, ilLen, out ilRet)) {
                        TOKEN_MANDATORY_LABEL tml = (TOKEN_MANDATORY_LABEL)Marshal.PtrToStructure(ilBuf, typeof(TOKEN_MANDATORY_LABEL));
                        if (tml.Label.Sid != IntPtr.Zero) {
                            IntPtr countPtr = GetSidSubAuthorityCount(tml.Label.Sid);
                            if (countPtr != IntPtr.Zero) {
                                byte subCount = Marshal.ReadByte(countPtr);
                                if (subCount > 0) {
                                    IntPtr ridPtr = GetSidSubAuthority(tml.Label.Sid, (uint)(subCount - 1));
                                    if (ridPtr != IntPtr.Zero) {
                                        integrityRid = Marshal.ReadInt32(ridPtr);
                                        gotAny = true;
                                    }
                                }
                            }
                        }
                    } else if (firstErr == 0) {
                        firstErr = Marshal.GetLastWin32Error();
                    }
                } finally {
                    Marshal.FreeHGlobal(ilBuf);
                }
            } else if (firstErr == 0 && ilProbeErr != 0 && ilProbeErr != ERROR_INSUFFICIENT_BUFFER) {
                firstErr = ilProbeErr;
            }

            if (!gotAny) {
                win32Error = firstErr;
                return false;
            }
            return true;
        } finally {
            if (hToken != IntPtr.Zero) CloseHandle(hToken);
        }
    }

    private static string TryGetProcessName(uint pid, IntPtr hProcess) {
        if (hProcess != IntPtr.Zero) {
            try {
                StringBuilder sb = new StringBuilder(1024);
                uint cap = (uint)sb.Capacity;
                if (QueryFullProcessImageNameW(hProcess, 0u, sb, ref cap) && cap > 0) {
                    string full = sb.ToString();
                    string baseName = System.IO.Path.GetFileNameWithoutExtension(full);
                    if (!string.IsNullOrEmpty(baseName)) return baseName;
                }
            } catch {}
        }
        if (pid > 0) {
            try {
                using (Process p = Process.GetProcessById((int)pid)) {
                    if (!string.IsNullOrEmpty(p.ProcessName)) return p.ProcessName;
                }
            } catch {}
        }
        return "";
    }

    public static CpForegroundUipiInfo ClassifyForegroundUipi(
        IntPtr hwnd,
        string windowTitle,
        string className,
        int fgPid,
        string processName,
        int selfPid,
        int ignorePid,
        bool fgElevated,
        int fgIntegrityRid,
        bool callerElevated,
        int callerIntegrityRid,
        int win32Error) {
        CpForegroundUipiInfo info = new CpForegroundUipiInfo {
            IsBlocked = false,
            Hwnd = hwnd,
            WindowTitle = windowTitle ?? "",
            ClassName = className ?? "",
            Pid = fgPid,
            ProcessName = processName ?? "",
            IsElevated = fgElevated,
            IntegrityRid = fgIntegrityRid,
            CallerIsElevated = callerElevated,
            CallerIntegrityRid = callerIntegrityRid,
            Win32Error = win32Error,
            Error = ""
        };

        if (hwnd == IntPtr.Zero) return info;
        if (fgPid <= 0 || fgPid == selfPid || (ignorePid > 0 && fgPid == ignorePid)) return info;

        if (win32Error == ERROR_ACCESS_DENIED && !callerElevated) {
            info.IsBlocked = true;
            info.IsElevated = true;
            info.Error = string.Format(
                "UIPI_FOREGROUND_BLOCKED: foreground process '{0}' (pid={1}) denied token/process query (Win32Error=5) while caller is non-elevated.",
                info.ProcessName, info.Pid);
            return info;
        }

        bool higherIl = (fgIntegrityRid >= 0 && callerIntegrityRid >= 0 && fgIntegrityRid > callerIntegrityRid);
        bool elevatedAboveCaller = (fgElevated && !callerElevated);
        if (higherIl || elevatedAboveCaller) {
            string fgIlStr = fgIntegrityRid >= 0 ? ("0x" + fgIntegrityRid.ToString("X")) : "unknown";
            string callerIlStr = callerIntegrityRid >= 0 ? ("0x" + callerIntegrityRid.ToString("X")) : "unknown";
            info.IsBlocked = true;
            info.Error = string.Format(
                "UIPI_FOREGROUND_BLOCKED: foreground process '{0}' (pid={1}) is elevated above caller (fgElevated={2}, fgIL={3}, callerElevated={4}, callerIL={5}).",
                info.ProcessName, info.Pid, info.IsElevated, fgIlStr, info.CallerIsElevated, callerIlStr);
            return info;
        }

        return info;
    }

    public static CpForegroundUipiInfo InspectForegroundWindowUipi() {
        return InspectForegroundWindowUipi(0);
    }

    public static CpForegroundUipiInfo InspectForegroundWindowUipi(int ignorePid) {
        bool callerElevated = false;
        int callerRid = -1;
        int callerErr = 0;
        TryQueryProcessPrivilege(GetCurrentProcess(), out callerElevated, out callerRid, out callerErr);

        int selfPid = (int)GetCurrentProcessId();
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) {
            return ClassifyForegroundUipi(IntPtr.Zero, "", "", 0, "", selfPid, ignorePid, false, -1, callerElevated, callerRid, 0);
        }

        StringBuilder titleSb = new StringBuilder(512);
        GetWindowTextW(fg, titleSb, titleSb.Capacity);
        string title = titleSb.ToString();

        StringBuilder classSb = new StringBuilder(256);
        GetClassNameW(fg, classSb, classSb.Capacity);
        string cls = classSb.ToString();

        uint fgPidU = 0;
        GetWindowThreadProcessId(fg, out fgPidU);
        int fgPid = (int)fgPidU;

        if (fgPid <= 0) {
            return ClassifyForegroundUipi(fg, title, cls, 0, "", selfPid, ignorePid, false, -1, callerElevated, callerRid, 0);
        }

        if (fgPid == selfPid) {
            string selfName = TryGetProcessName(fgPidU, GetCurrentProcess());
            return ClassifyForegroundUipi(fg, title, cls, fgPid, selfName, selfPid, ignorePid, callerElevated, callerRid, callerElevated, callerRid, 0);
        }

        bool fgElevated = false;
        int fgRid = -1;
        int win32Err = 0;
        string procName = "";

        IntPtr hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, fgPidU);
        if (hProc == IntPtr.Zero) {
            win32Err = Marshal.GetLastWin32Error();
            procName = TryGetProcessName(fgPidU, IntPtr.Zero);
        } else {
            try {
                procName = TryGetProcessName(fgPidU, hProc);
                int tokErr = 0;
                if (!TryQueryProcessPrivilege(hProc, out fgElevated, out fgRid, out tokErr)) {
                    win32Err = tokErr;
                }
            } finally {
                CloseHandle(hProc);
            }
        }

        return ClassifyForegroundUipi(fg, title, cls, fgPid, procName, selfPid, ignorePid, fgElevated, fgRid, callerElevated, callerRid, win32Err);
    }

    public static CpForegroundUipiInfo InspectForegroundWindowUipiForWindow(IntPtr targetHwnd) {
        uint targetPid = 0;
        if (targetHwnd != IntPtr.Zero) {
            GetWindowThreadProcessId(targetHwnd, out targetPid);
        }
        return InspectForegroundWindowUipi((int)targetPid);
    }

    public static bool TryActivateWindowOnce(IntPtr hWnd) {
        ShowWindowAsync(hWnd, IsIconic(hWnd) ? 9 : 5);

        uint curTid = GetCurrentThreadId();
        IntPtr fgWnd = GetForegroundWindow();
        uint unusedPid = 0;
        uint fgTid = (fgWnd != IntPtr.Zero && IsWindowResponsive(fgWnd)) ? GetWindowThreadProcessId(fgWnd, out unusedPid) : 0u;
        uint targetTid = GetWindowThreadProcessId(hWnd, out unusedPid);

        bool attachedFg = false;
        bool attachedTarget = false;
        try {
            if (fgTid != 0u && fgTid != curTid) {
                attachedFg = AttachThreadInput(curTid, fgTid, true);
            }
            if (targetTid != 0u && targetTid != curTid && targetTid != fgTid) {
                attachedTarget = AttachThreadInput(curTid, targetTid, true);
            }
            BringWindowToTop(hWnd);
            SetForegroundWindow(hWnd);
        } finally {
            if (attachedTarget) AttachThreadInput(curTid, targetTid, false);
            if (attachedFg) AttachThreadInput(curTid, fgTid, false);
        }
        System.Threading.Thread.Sleep(50);

        if (GetForegroundWindow() != hWnd) {
            SwitchToThisWindow(hWnd, true);
            BringWindowToTop(hWnd);
            SetForegroundWindow(hWnd);
            System.Threading.Thread.Sleep(50);
        }
        return (GetForegroundWindow() == hWnd);
    }

    public static CpForegroundRetryResult ForceForegroundWindowWithCallbacks(
        IntPtr hWnd,
        int maxAttempts,
        int retryDelayMs,
        Func<IntPtr, bool> isValidWindow,
        Func<IntPtr, bool> isForeground,
        Func<IntPtr, bool> isResponsive,
        Func<IntPtr, CpForegroundUipiInfo> inspectUipi,
        Func<IntPtr, bool> tryActivateOnce,
        Action<int> sleepMs) {
        CpForegroundRetryResult res = new CpForegroundRetryResult {
            Succeeded = false,
            Attempts = 0,
            RetrySleeps = 0,
            Reason = "",
            UipiInfo = null
        };

        if (hWnd == IntPtr.Zero) {
            res.Reason = "zero_hwnd";
            return res;
        }
        if (maxAttempts < 1) maxAttempts = 1;
        if (retryDelayMs < 0) retryDelayMs = 0;

        if (!isValidWindow(hWnd)) {
            res.Reason = "invalid_hwnd";
            return res;
        }
        if (isForeground(hWnd)) {
            res.Succeeded = true;
            res.Reason = "already_foreground";
            return res;
        }
        if (!isResponsive(hWnd)) {
            res.Reason = "unresponsive";
            return res;
        }

        CpForegroundUipiInfo uipi = inspectUipi(hWnd);
        res.UipiInfo = uipi;
        if (uipi != null && uipi.IsBlocked) {
            res.Reason = "uipi_blocked";
            return res;
        }

        for (int attempt = 1; attempt <= maxAttempts; attempt++) {
            if (attempt > 1) {
                if (!isValidWindow(hWnd)) {
                    res.Reason = "invalid_hwnd";
                    return res;
                }
                if (isForeground(hWnd)) {
                    res.Succeeded = true;
                    res.Reason = "activated";
                    return res;
                }
                if (!isResponsive(hWnd)) {
                    res.Reason = "unresponsive";
                    return res;
                }
                uipi = inspectUipi(hWnd);
                res.UipiInfo = uipi;
                if (uipi != null && uipi.IsBlocked) {
                    res.Reason = "uipi_blocked";
                    return res;
                }

                if (retryDelayMs > 0) {
                    sleepMs(retryDelayMs);
                }
                res.RetrySleeps++;

                if (!isValidWindow(hWnd)) {
                    res.Reason = "invalid_hwnd";
                    return res;
                }
                if (isForeground(hWnd)) {
                    res.Succeeded = true;
                    res.Reason = "activated";
                    return res;
                }
                if (!isResponsive(hWnd)) {
                    res.Reason = "unresponsive";
                    return res;
                }
                uipi = inspectUipi(hWnd);
                res.UipiInfo = uipi;
                if (uipi != null && uipi.IsBlocked) {
                    res.Reason = "uipi_blocked";
                    return res;
                }
            }

            res.Attempts++;
            if (tryActivateOnce(hWnd) || isForeground(hWnd)) {
                res.Succeeded = true;
                res.Reason = "activated";
                return res;
            }
        }

        res.Reason = "retries_exhausted";
        return res;
    }

    public static CpForegroundRetryResult ForceForegroundWindowDetailed(IntPtr hWnd, int maxAttempts, int retryDelayMs) {
        return ForceForegroundWindowWithCallbacks(
            hWnd,
            maxAttempts,
            retryDelayMs,
            IsWindow,
            delegate(IntPtr w) { return GetForegroundWindow() == w; },
            IsWindowResponsive,
            InspectForegroundWindowUipiForWindow,
            TryActivateWindowOnce,
            System.Threading.Thread.Sleep);
    }

    public static bool ForceForegroundWindow(IntPtr hWnd, int maxAttempts, int retryDelayMs) {
        if (hWnd == IntPtr.Zero) return false;
        return ForceForegroundWindowDetailed(hWnd, maxAttempts, retryDelayMs).Succeeded;
    }

    public static bool ForceForegroundWindow(IntPtr hWnd) {
        return ForceForegroundWindow(hWnd, 3, 400);
    }

    public static bool SendKeyPulse(IntPtr hWnd, ushort vk, ushort scan, bool isExtended, bool tryActivate) {
        if (hWnd == IntPtr.Zero) return false;
        if (tryActivate) {
            if (!ForceForegroundWindow(hWnd)) {
                return false;
            }
        }
        if (GetForegroundWindow() != hWnd) {
            return false;
        }
        const uint INPUT_KEYBOARD = 1;
        const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
        const uint KEYEVENTF_KEYUP = 0x0002;
        const uint KEYEVENTF_SCANCODE = 0x0008;
        uint extFlag = isExtended ? KEYEVENTF_EXTENDEDKEY : 0u;

        INPUT[] down = new INPUT[1];
        down[0].type = INPUT_KEYBOARD;
        down[0].u.ki.wVk = vk;
        down[0].u.ki.wScan = scan;
        down[0].u.ki.dwFlags = KEYEVENTF_SCANCODE | extFlag;
        uint s1 = SendInput(1, down, Marshal.SizeOf(typeof(INPUT)));
        if (s1 != 1u) return false;

        System.Threading.Thread.Sleep(50);

        INPUT[] up = new INPUT[1];
        up[0].type = INPUT_KEYBOARD;
        up[0].u.ki.wVk = vk;
        up[0].u.ki.wScan = scan;
        up[0].u.ki.dwFlags = KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP | extFlag;
        uint s2 = SendInput(1, up, Marshal.SizeOf(typeof(INPUT)));
        return (s2 == 1u);
    }

    public static bool SendSpacePulse(IntPtr hWnd) {
        return SendKeyPulse(hWnd, 0x20, 0x39, false, true);
    }

    public static bool SendSpacePulse(IntPtr hWnd, bool tryActivate) {
        return SendKeyPulse(hWnd, 0x20, 0x39, false, tryActivate);
    }

    public static bool TryGetWindowBounds(IntPtr hWnd, out int x, out int y, out int w, out int h) {
        x = 0; y = 0; w = 0; h = 0;
        if (hWnd == IntPtr.Zero) return false;
        RECT cr;
        if (GetClientRect(hWnd, out cr)) {
            int cw = cr.Right - cr.Left;
            int ch = cr.Bottom - cr.Top;
            if (cw >= 100 && ch >= 100) {
                POINT pt = new POINT { X = cr.Left, Y = cr.Top };
                if (ClientToScreen(hWnd, ref pt)) {
                    x = pt.X;
                    y = pt.Y;
                    w = cw;
                    h = ch;
                    return true;
                }
            }
        }
        RECT wr;
        if (!GetWindowRect(hWnd, out wr)) return false;
        int rw = wr.Right - wr.Left;
        int rh = wr.Bottom - wr.Top;
        if (rw <= 16 || rh <= 16) return false;
        x = wr.Left;
        y = wr.Top;
        w = rw;
        h = rh;
        return true;
    }

    public static bool IsBitmapNearBlack(Bitmap bmp) {
        if (bmp == null || bmp.Width <= 0 || bmp.Height <= 0) return true;
        int grid = 8;
        for (int gy = 0; gy < grid; gy++) {
            int y = Math.Min(bmp.Height - 1, (int)((gy + 0.5) * bmp.Height / grid));
            for (int gx = 0; gx < grid; gx++) {
                int x = Math.Min(bmp.Width - 1, (int)((gx + 0.5) * bmp.Width / grid));
                Color c = bmp.GetPixel(x, y);
                if (c.R >= 10 || c.G >= 10 || c.B >= 10) {
                    return false;
                }
            }
        }
        return true;
    }

    public static bool IsPngFileNearBlack(string pngPath) {
        using (Bitmap bmp = new Bitmap(pngPath)) {
            return IsBitmapNearBlack(bmp);
        }
    }

    public static bool CaptureWindowPng(IntPtr hWnd, string outPath, int maxAttempts, int sleepMs) {
        if (hWnd == IntPtr.Zero) return false;
        if (maxAttempts < 1) maxAttempts = 1;
        if (sleepMs < 50) sleepMs = 50;
        SetProcessDPIAware();
        ForceForegroundWindow(hWnd);
        System.Threading.Thread.Sleep(sleepMs);
        for (int attempt = 0; attempt < maxAttempts; attempt++) {
            int x, y, w, h;
            if (!TryGetWindowBounds(hWnd, out x, out y, out w, out h)) return false;
            using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
                using (Graphics g = Graphics.FromImage(bmp)) {
                    g.CopyFromScreen(x, y, 0, 0, new Size(w, h), CopyPixelOperation.SourceCopy);
                }
                if (!IsBitmapNearBlack(bmp)) {
                    bmp.Save(outPath, ImageFormat.Png);
                    return true;
                }
            }
            if (attempt < (maxAttempts - 1)) {
                ForceForegroundWindow(hWnd);
                System.Threading.Thread.Sleep(sleepMs);
            }
        }
        try {
            if (System.IO.File.Exists(outPath)) System.IO.File.Delete(outPath);
        } catch {}
        return false;
    }
}
'@
    Add-Type -TypeDefinition $cpGitlNativeCs -ReferencedAssemblies System.Drawing -Language CSharp
}

function Get-CpJsonProp {
    param([object]$Obj, [string]$Name, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Normalize-CpFullDir {
    param([string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Get-CpSaveDirNewestWriteUtcTicks {
    param([string]$DirPath)
    if ([string]::IsNullOrWhiteSpace($DirPath) -or -not [System.IO.Directory]::Exists($DirPath)) {
        return [int64]0
    }
    $newest = [int64]0
    try {
        foreach ($f in [System.IO.Directory]::GetFiles($DirPath, '*', [System.IO.SearchOption]::AllDirectories)) {
            try {
                $t = [int64][System.IO.File]::GetLastWriteTimeUtc($f).Ticks
                if ($t -gt $newest) { $newest = $t }
            } catch {}
        }
    } catch {}
    if ($newest -le 0) {
        try { $newest = [int64][System.IO.Directory]::GetLastWriteTimeUtc($DirPath).Ticks } catch {}
    }
    return $newest
}

function Test-CpIsReparsePoint {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        if ([System.IO.Directory]::Exists($Path) -or [System.IO.File]::Exists($Path)) {
            $attr = [System.IO.File]::GetAttributes($Path)
            return (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        }
    } catch {}
    return $false
}

function Test-CpHasNestedReparsePoint {
    param([string]$RootDir)
    if ([string]::IsNullOrWhiteSpace($RootDir) -or -not [System.IO.Directory]::Exists($RootDir)) {
        return $false
    }
    if (Test-CpIsReparsePoint -Path $RootDir) { return $true }
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($RootDir)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        $subDirs = @()
        try { $subDirs = [System.IO.Directory]::GetDirectories($cur) } catch { return $true }
        foreach ($sd in $subDirs) {
            if (Test-CpIsReparsePoint -Path $sd) { return $true }
            $stack.Push($sd)
        }
        $files = @()
        try { $files = [System.IO.Directory]::GetFiles($cur) } catch { return $true }
        foreach ($f in $files) {
            if (Test-CpIsReparsePoint -Path $f) { return $true }
        }
    }
    return $false
}

function Remove-CpDirectoryWithRetry {
    param(
        [string]$Path,
        [int]$MaxAttempts = 5,
        [int]$DelayMs = 400
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [System.IO.Directory]::Exists($Path)) { return $true }
    if (Test-CpIsReparsePoint -Path $Path) {
        Write-Warning ("Refusing recursive delete of ReparsePoint directory: {0}" -f $Path)
        return $false
    }
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        try {
            try {
                foreach ($f in [System.IO.Directory]::GetFiles($Path, '*', [System.IO.SearchOption]::AllDirectories)) {
                    try {
                        $fa = [System.IO.File]::GetAttributes($f)
                        if (($fa -band ([System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System)) -ne 0) {
                            [System.IO.File]::SetAttributes($f, [System.IO.FileAttributes]::Normal)
                        }
                    } catch {}
                }
            } catch {}
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return $true
        } catch {
            if ($i -eq $MaxAttempts) { return $false }
            Start-Sleep -Milliseconds $DelayMs
        }
    }
    return $false
}

function Resolve-CpBrokerPaths {
    param([string]$BrokerRoot = '')
    $eff = $BrokerRoot
    if ([string]::IsNullOrWhiteSpace($eff)) { $eff = [string]$env:CP_LOCK_BROKER_ROOT }
    if ([string]::IsNullOrWhiteSpace($eff)) { $eff = Join-Path $env:LOCALAPPDATA 'cp_broker' }
    $eff = Normalize-CpFullDir $eff
    $stateDir = Join-Path $eff 'state'
    $savesDir = Join-Path $eff 'saves'
    return [ordered]@{
        BrokerRoot          = $eff
        StateDir            = $stateDir
        SavesDir            = $savesDir
        BackupsDir          = (Join-Path $savesDir 'backups')
        ManagedGamePath     = (Join-Path $stateDir 'managed_game.json')
        HumanActivityPath   = (Join-Path $stateDir 'human_activity.json')
        LastManagedExitPath = (Join-Path $stateDir 'last_managed_exit.json')
        WarmSessionPath     = (Join-Path $stateDir 'warm_gitl_session.json')
        WarmIpcDir          = (Join-Path $stateDir 'warm_ipc')
        ActiveJournalPath   = (Join-Path $savesDir 'active_save_journal.json')
        HumanPausePath      = (Join-Path $eff 'HUMAN_PAUSE')
    }
}

function Remove-CpFileWithRetry {
    param(
        [string]$Path,
        [int]$MaxAttempts = 6,
        [int]$DelayStepMs = 100
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        if (-not [System.IO.File]::Exists($Path)) { return }
        try {
            [System.IO.File]::Delete($Path)
            return
        } catch {
            Start-Sleep -Milliseconds ($DelayStepMs * $attempt)
        }
    }
    try { if ([System.IO.File]::Exists($Path)) { [System.IO.File]::Delete($Path) } } catch {}
}

function Read-CpJsonShared {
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

function Write-CpJsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][object]$Object,
        [int]$Depth = 15,
        [switch]$Compress
    )
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not [System.IO.Directory]::Exists($parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $jsonText = if ($Compress) {
        $Object | ConvertTo-Json -Depth $Depth -Compress
    } else {
        $Object | ConvertTo-Json -Depth $Depth
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $lastErr = $null
    for ($attempt = 1; $attempt -le 8; $attempt++) {
        $tmpPath = "{0}.tmp.{1}.{2}" -f $Path, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
        try {
            [System.IO.File]::WriteAllText($tmpPath, $jsonText, $utf8NoBom)
            if ([System.IO.File]::Exists($Path)) {
                [System.IO.File]::Replace($tmpPath, $Path, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmpPath, $Path)
            }
            return
        } catch {
            $lastErr = $_
            if ([System.IO.File]::Exists($tmpPath)) {
                try { [System.IO.File]::Delete($tmpPath) } catch {}
            }
            if ($attempt -lt 8) {
                Start-Sleep -Milliseconds (120 * $attempt)
            }
        }
    }
    throw ("Write-CpJsonAtomic failed for '{0}': {1}" -f $Path, $lastErr.Exception.Message)
}

function Get-CpProcessCreationTicks {
    param([Parameter(Mandatory = $true)][int]$TargetPid)
    return [int64][CpGitlNativeV1]::TryGetProcessCreationTicks($TargetPid)
}

function Test-CpProcessAliveExact {
    param(
        [Parameter(Mandatory = $true)][int]$TargetPid,
        [int64]$ExpectedCreationTicks = 0
    )
    return [bool][CpGitlNativeV1]::IsProcessAliveExact($TargetPid, $ExpectedCreationTicks)
}

function Write-CpManagedGameRecord {
    param(
        [Parameter(Mandatory = $true)][string]$RecordPath,
        [Parameter(Mandatory = $true)][int]$GamePid,
        [Parameter(Mandatory = $true)][int64]$StartFileTimeTicks,
        [string]$ExePath = '',
        [string]$RunId = ''
    )
    $startUtcIso = [DateTime]::FromFileTimeUtc($StartFileTimeTicks).ToString('o')
    $nowTicks = [int64][DateTime]::UtcNow.Ticks
    $rec = [ordered]@{
        pid                  = $GamePid
        start_time_utc_ticks = $StartFileTimeTicks
        start_time_utc       = $startUtcIso
        exe_path             = $ExePath
        run_id               = $RunId
        last_alive_utc_ticks = $nowTicks
    }
    Write-CpJsonAtomic -Path $RecordPath -Object $rec -Depth 5
}

function Update-CpManagedGameHeartbeat {
    param(
        [Parameter(Mandatory = $true)][string]$RecordPath,
        [Parameter(Mandatory = $true)][int]$GamePid,
        [Parameter(Mandatory = $true)][int64]$StartFileTimeTicks,
        [string]$ExePath = '',
        [string]$RunId = ''
    )
    if ([string]::IsNullOrWhiteSpace($ExePath) -or [string]::IsNullOrWhiteSpace($RunId)) {
        $exRes = Read-CpJsonShared -Path $RecordPath
        if ($exRes.Status -eq 'Ok') {
            if ([string]::IsNullOrWhiteSpace($ExePath)) { $ExePath = [string](Get-CpJsonProp $exRes.Value 'exe_path' '') }
            if ([string]::IsNullOrWhiteSpace($RunId))   { $RunId   = [string](Get-CpJsonProp $exRes.Value 'run_id' '') }
        }
    }
    Write-CpManagedGameRecord -RecordPath $RecordPath -GamePid $GamePid -StartFileTimeTicks $StartFileTimeTicks -ExePath $ExePath -RunId $RunId
}

function Remove-CpManagedGameRecord {
    param([string]$RecordPath)
    if (-not [string]::IsNullOrWhiteSpace($RecordPath) -and [System.IO.File]::Exists($RecordPath)) {
        Remove-CpFileWithRetry -Path $RecordPath
    }
}

function Test-CpManagedGameOwnership {
    param(
        [Parameter(Mandatory = $true)][int]$TargetPid,
        [Parameter(Mandatory = $true)][int64]$TargetStartUtcTicks,
        [Parameter(Mandatory = $true)][string]$RecordPath
    )
    if ([string]::IsNullOrWhiteSpace($RecordPath)) {
        return $false
    }
    $res = Read-CpJsonShared -Path $RecordPath
    if ($res.Status -ne 'Ok') {
        return $false
    }
    $recPid = [int](Get-CpJsonProp $res.Value 'pid' -1)
    $recTicks = [int64](Get-CpJsonProp $res.Value 'start_time_utc_ticks' -1)
    return ($recPid -eq $TargetPid) -and ($recTicks -eq $TargetStartUtcTicks)
}

function Stop-CpManagedCyberpunkProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ExpectedPid,
        [Parameter(Mandatory = $true)][int64]$ExpectedFileTimeTicks,
        [Parameter(Mandatory = $true)][string]$RecordPath,
        [string]$Reason = 'managed cleanup',
        [string]$LastManagedExitPath = '',
        [string]$RunId = '',
        [int]$WaitTimeoutSec = 15
    )
    $p = $null
    try {
        $p = Get-Process -Id $ExpectedPid -ErrorAction SilentlyContinue
    } catch {}
    if ($null -ne $p -and -not $p.HasExited) {
        $actualTicks = [int64][CpGitlNativeV1]::TryGetProcessCreationTicks($ExpectedPid)
        if ($actualTicks -le 0) {
            try { $actualTicks = [int64]$p.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
        }
        if ($ExpectedFileTimeTicks -gt 0 -and $actualTicks -ne $ExpectedFileTimeTicks) {
            throw "Refusing to stop PID ${ExpectedPid}: start_time_utc_ticks mismatch (expected $ExpectedFileTimeTicks, got $actualTicks)."
        }
        if ($ExpectedPid -ne $PID) {
            $effTimeout = [Math]::Max(1, $WaitTimeoutSec)
            try { Stop-Process -Id $ExpectedPid -Force -ErrorAction SilentlyContinue } catch {}
            try { Wait-Process -Id $ExpectedPid -Timeout $effTimeout -ErrorAction SilentlyContinue } catch {}
        } else {
            Write-Warning ("Refusing to self-terminate current process PID {0} ({1})." -f $ExpectedPid, $Reason)
        }
    }
    $stillAlive = Test-CpProcessAliveExact -TargetPid $ExpectedPid -ExpectedCreationTicks $ExpectedFileTimeTicks
    if ($stillAlive) {
        Write-Warning ("Managed process PID {0} is still alive after stop attempt ({1}); preserving managed_game.json." -f $ExpectedPid, $Reason)
        return $false
    }
    $effLmePath = $LastManagedExitPath
    if ([string]::IsNullOrWhiteSpace($effLmePath) -and -not [string]::IsNullOrWhiteSpace($RecordPath)) {
        $recParent = [System.IO.Path]::GetDirectoryName($RecordPath)
        if (-not [string]::IsNullOrWhiteSpace($recParent)) {
            $effLmePath = Join-Path $recParent 'last_managed_exit.json'
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($effLmePath)) {
        $nowTicks = [int64][DateTime]::UtcNow.Ticks
        try {
            Write-CpLastManagedExit -RecordPath $effLmePath -GamePid $ExpectedPid -StartFileTimeTicks $ExpectedFileTimeTicks -RunId $RunId -ExitUtcTicks $nowTicks -SavesSettledUtcTicks $nowTicks
        } catch {
            Write-Warning ("Stop-CpManagedCyberpunkProcess: Write-CpLastManagedExit failed for '{0}': {1}" -f $effLmePath, $_.Exception.Message)
        }
    }
    Remove-CpManagedGameRecord -RecordPath $RecordPath
    return $true
}

function Write-CpLastManagedExit {
    param(
        [string]$RecordPath,
        [int]$GamePid = 0,
        [int64]$StartFileTimeTicks = 0,
        [string]$RunId = '',
        [int64]$ExitUtcTicks = 0,
        [int64]$SavesSettledUtcTicks = 0
    )
    if ([string]::IsNullOrWhiteSpace($RecordPath)) { return }
    $existing = $null
    $exRes = Read-CpJsonShared -Path $RecordPath
    if ($exRes.Status -eq 'Ok') {
        $existing = $exRes.Value
    }
    $nowTicks = [int64][DateTime]::UtcNow.Ticks
    if ($GamePid -le 0 -and $null -ne $existing) { $GamePid = [int](Get-CpJsonProp $existing 'pid' 0) }
    if ($StartFileTimeTicks -le 0 -and $null -ne $existing) { $StartFileTimeTicks = [int64](Get-CpJsonProp $existing 'start_time_utc_ticks' 0) }
    if ([string]::IsNullOrWhiteSpace($RunId) -and $null -ne $existing) { $RunId = [string](Get-CpJsonProp $existing 'run_id' '') }
    if ($ExitUtcTicks -le 0) {
        $prevExit = [int64](Get-CpJsonProp $existing 'exit_utc_ticks' 0)
        $ExitUtcTicks = if ($prevExit -gt 0) { $prevExit } else { $nowTicks }
    }
    if ($SavesSettledUtcTicks -le 0) {
        $prevSettle = [int64](Get-CpJsonProp $existing 'saves_settled_utc_ticks' 0)
        $SavesSettledUtcTicks = [Math]::Max($prevSettle, $ExitUtcTicks)
    }
    $rec = [ordered]@{
        schemaVersion           = 1
        pid                     = $GamePid
        start_time_utc_ticks    = $StartFileTimeTicks
        run_id                  = $RunId
        exit_utc_ticks          = $ExitUtcTicks
        saves_settled_utc_ticks = $SavesSettledUtcTicks
    }
    Write-CpJsonAtomic -Path $RecordPath -Object $rec -Depth 4
}

function Write-CpHumanActivityIfUnmanaged {
    param(
        [Parameter(Mandatory = $true)][string]$StateDir,
        [string]$GameProcessName = 'Cyberpunk2077',
        [int]$CooldownSeconds = 30
    )
    $running = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
    if ($running.Count -eq 0) { return $false }

    $mgPath = Join-Path $StateDir 'managed_game.json'
    $lmePath = Join-Path $StateDir 'last_managed_exit.json'
    $haPath = Join-Path $StateDir 'human_activity.json'

    $managedPid = 0
    $managedTicks = [int64]0
    $hasManaged = $false
    $mgRes = Read-CpJsonShared -Path $mgPath
    $mgIoError = ($mgRes.Status -eq 'IoError')
    if ($mgRes.Status -eq 'Ok') {
        $managedPid = [int](Get-CpJsonProp $mgRes.Value 'pid' 0)
        $managedTicks = [int64](Get-CpJsonProp $mgRes.Value 'start_time_utc_ticks' 0)
        if ($managedPid -gt 0 -and $managedTicks -gt 0) { $hasManaged = $true }
    }

    $lmePid = 0
    $lmeTicks = [int64]0
    $hasLme = $false
    $lmeRes = Read-CpJsonShared -Path $lmePath
    if ($lmeRes.Status -eq 'Ok') {
        $lmePid = [int](Get-CpJsonProp $lmeRes.Value 'pid' 0)
        $lmeTicks = [int64](Get-CpJsonProp $lmeRes.Value 'start_time_utc_ticks' 0)
        if ($lmePid -gt 0 -and $lmeTicks -gt 0) { $hasLme = $true }
    }

    $didRecheck = $false
    $unmProc = $null
    foreach ($p in $running) {
        $procId = [int]$p.Id
        $pTicks = [int64][CpGitlNativeV1]::TryGetProcessCreationTicks($procId)
        if ($pTicks -le 0) {
            try { $pTicks = [int64]$p.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
        }
        if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
            ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
            continue
        }
        # Fresh re-check on initial miss to guard startup/teardown swap window
        if (-not $didRecheck) {
            $didRecheck = $true
            $mgRetryAttempts = if ($mgIoError) { 1 } else { 6 }
            $mgRes2 = Read-CpJsonShared -Path $mgPath -MaxAttempts $mgRetryAttempts
            $mgIoError = ($mgRes2.Status -eq 'IoError')
            $managedPid = 0
            $managedTicks = [int64]0
            $hasManaged = $false
            if ($mgRes2.Status -eq 'Ok') {
                $managedPid = [int](Get-CpJsonProp $mgRes2.Value 'pid' 0)
                $managedTicks = [int64](Get-CpJsonProp $mgRes2.Value 'start_time_utc_ticks' 0)
                if ($managedPid -gt 0 -and $managedTicks -gt 0) { $hasManaged = $true }
            }
            $lmeRes2 = Read-CpJsonShared -Path $lmePath
            $lmePid = 0
            $lmeTicks = [int64]0
            $hasLme = $false
            if ($lmeRes2.Status -eq 'Ok') {
                $lmePid = [int](Get-CpJsonProp $lmeRes2.Value 'pid' 0)
                $lmeTicks = [int64](Get-CpJsonProp $lmeRes2.Value 'start_time_utc_ticks' 0)
                if ($lmePid -gt 0 -and $lmeTicks -gt 0) { $hasLme = $true }
            }
            if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
                continue
            }
        }
        if ($pTicks -le 0) {
            if (($hasManaged -and $procId -eq $managedPid) -or ($hasLme -and $procId -eq $lmePid)) {
                for ($w = 0; $w -lt 5; $w++) {
                    Start-Sleep -Milliseconds 100
                    $deadStep = $false
                    try { $p.Refresh(); if ($p.HasExited) { $deadStep = $true } } catch { $deadStep = $true }
                    if ($deadStep -or $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue) -or (-not [CpGitlNativeV1]::IsProcessAliveExact($procId, 0))) {
                        break
                    }
                    $pTicks = [int64][CpGitlNativeV1]::TryGetProcessCreationTicks($procId)
                    if ($pTicks -gt 0) { break }
                }
            }
            $isDead = $false
            try { $p.Refresh(); if ($p.HasExited) { $isDead = $true } } catch { $isDead = $true }
            if (-not $isDead -and $null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) { $isDead = $true }
            if ($isDead -or (-not [CpGitlNativeV1]::IsProcessAliveExact($procId, 0))) {
                continue
            }
            if ($pTicks -le 0) {
                $pTicks = [int64][CpGitlNativeV1]::TryGetProcessCreationTicks($procId)
            }
            if (($hasManaged -and $procId -eq $managedPid -and $pTicks -eq $managedTicks) -or
                ($hasLme -and $procId -eq $lmePid -and $pTicks -eq $lmeTicks)) {
                continue
            }
            # Never stamp start_ticks == 0 for a terminating/vanishing PID
            if ($pTicks -le 0) {
                try { $p.Refresh(); if ($p.HasExited) { continue } } catch { continue }
                if ($null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) { continue }
            }
        }
        # Persistent IoError on existing managed_game.json: ownership cannot be disproven; never stamp human_activity.json
        if ($mgIoError) {
            return $false
        }
        $unmProc = @{ Id = $procId; Ticks = $pTicks }
        break
    }
    if ($null -eq $unmProc) { return $false }

    $nowUtc = [DateTime]::UtcNow
    $nowTicks = [int64]$nowUtc.Ticks
    $cooldownTicks = [int64]([Math]::Max(0, $CooldownSeconds)) * 10000000L
    $prevUntil = [int64]0
    $haRes = Read-CpJsonShared -Path $haPath
    if ($haRes.Status -eq 'Ok') {
        $prevUntil = [int64](Get-CpJsonProp $haRes.Value 'cooldown_until_utc_ticks' 0)
    }
    $actObj = [ordered]@{
        schemaVersion                   = 1
        last_seen_unmanaged_pid         = $unmProc.Id
        last_seen_unmanaged_start_ticks = $unmProc.Ticks
        last_seen_unmanaged_utc_ticks   = $nowTicks
        last_seen_unmanaged_utc         = $nowUtc.ToString('o')
        cooldown_until_utc_ticks        = [Math]::Max($prevUntil, $nowTicks + $cooldownTicks)
        last_source                     = 'process'
    }
    Write-CpJsonAtomic -Path $haPath -Object $actObj -Depth 4
    return $true
}

function Test-CpProcessHangState {
    param(
        [bool]$IsResponding,
        [double]$UnresponsiveSec,
        [bool]$CheckHeartbeat,
        [double]$HeartbeatAgeSec,
        [double]$ThresholdSec = 25.0
    )
    if ($ThresholdSec -le 0) {
        return [ordered]@{ IsHung = $false; Reason = '' }
    }
    if ((-not $IsResponding) -and ($UnresponsiveSec -ge $ThresholdSec)) {
        return [ordered]@{ IsHung = $true; Reason = ("Windows process not responding for {0:F1}s (>= {1:F1}s)" -f $UnresponsiveSec, $ThresholdSec) }
    }
    if ($CheckHeartbeat -and ($HeartbeatAgeSec -ge $ThresholdSec)) {
        return [ordered]@{ IsHung = $true; Reason = ("CET main-loop heartbeat (gitl_ready.json) stale for {0:F1}s (>= {1:F1}s)" -f $HeartbeatAgeSec, $ThresholdSec) }
    }
    return [ordered]@{ IsHung = $false; Reason = '' }
}

function ConvertTo-CpIntPtr {
    param([object]$Value)
    if ($null -eq $Value) { return [IntPtr]::Zero }
    if ($Value -is [IntPtr]) { return $Value }
    $n = [int64]$Value
    if ([IntPtr]::Size -eq 8) {
        return (New-Object System.IntPtr ($n))
    }
    return (New-Object System.IntPtr ([int]$n))
}

function ConvertTo-CpForegroundUipiInfo {
    param(
        [object]$InputObject,
        [int]$IgnorePid = 0
    )
    if ($null -eq $InputObject) {
        return [CpGitlNativeV1]::ClassifyForegroundUipi([IntPtr]::Zero, '', '', 0, '', $PID, $IgnorePid, $false, -1, $false, -1, 0)
    }
    if ($InputObject -is [CpForegroundUipiInfo]) {
        if ($IgnorePid -le 0 -or $InputObject.Pid -ne $IgnorePid) {
            return $InputObject
        }
        return [CpGitlNativeV1]::ClassifyForegroundUipi(
            $InputObject.Hwnd,
            [string]$InputObject.WindowTitle,
            [string]$InputObject.ClassName,
            [int]$InputObject.Pid,
            [string]$InputObject.ProcessName,
            $PID,
            $IgnorePid,
            [bool]$InputObject.IsElevated,
            [int]$InputObject.IntegrityRid,
            [bool]$InputObject.CallerIsElevated,
            [int]$InputObject.CallerIntegrityRid,
            [int]$InputObject.Win32Error)
    }

    $hwndVal    = ConvertTo-CpIntPtr (Get-CpJsonProp $InputObject 'Hwnd' ([IntPtr]::Zero))
    $titleVal   = [string](Get-CpJsonProp $InputObject 'WindowTitle' '')
    $clsVal     = [string](Get-CpJsonProp $InputObject 'ClassName' '')
    $fgPidVal   = [int](Get-CpJsonProp $InputObject 'Pid' 0)
    $procVal    = [string](Get-CpJsonProp $InputObject 'ProcessName' '')
    $selfPidVal = [int](Get-CpJsonProp $InputObject 'SelfPid' $PID)
    $fgElevVal  = [bool](Get-CpJsonProp $InputObject 'IsElevated' $false)
    $fgRidVal   = [int](Get-CpJsonProp $InputObject 'IntegrityRid' -1)
    $cElevVal   = [bool](Get-CpJsonProp $InputObject 'CallerIsElevated' $false)
    $cRidVal    = [int](Get-CpJsonProp $InputObject 'CallerIntegrityRid' -1)
    $errVal     = [int](Get-CpJsonProp $InputObject 'Win32Error' 0)

    return [CpGitlNativeV1]::ClassifyForegroundUipi(
        $hwndVal, $titleVal, $clsVal, $fgPidVal, $procVal,
        $selfPidVal, $IgnorePid, $fgElevVal, $fgRidVal, $cElevVal, $cRidVal, $errVal)
}

function ConvertFrom-CpForegroundUipiInfo {
    param([CpForegroundUipiInfo]$Info)
    if ($null -eq $Info) { return $null }
    return [pscustomobject]@{
        IsBlocked          = [bool]$Info.IsBlocked
        Hwnd               = $Info.Hwnd
        WindowTitle        = [string]$Info.WindowTitle
        ClassName          = [string]$Info.ClassName
        Pid                = [int]$Info.Pid
        ProcessName        = [string]$Info.ProcessName
        IsElevated         = [bool]$Info.IsElevated
        IntegrityRid       = [int]$Info.IntegrityRid
        CallerIsElevated   = [bool]$Info.CallerIsElevated
        CallerIntegrityRid = [int]$Info.CallerIntegrityRid
        Win32Error         = [int]$Info.Win32Error
        Error              = [string]$Info.Error
    }
}

function Get-CpForegroundWindowInfo {
    param(
        [int]$IgnorePid = 0
    )
    $raw = [CpGitlNativeV1]::InspectForegroundWindowUipi($IgnorePid)
    return (ConvertFrom-CpForegroundUipiInfo -Info $raw)
}

function Test-CpForegroundUipiBlocked {
    param(
        [int]$IgnorePid = 0,
        [int]$ConfirmRetryMs = 0,
        [scriptblock]$ProbeScript = $null,
        [scriptblock]$SleepScript = $null
    )
    $runProbe = {
        if ($null -ne $ProbeScript) {
            $rawSnap = & $ProbeScript
            $classified = ConvertTo-CpForegroundUipiInfo -InputObject $rawSnap -IgnorePid $IgnorePid
            return (ConvertFrom-CpForegroundUipiInfo -Info $classified)
        }
        return (Get-CpForegroundWindowInfo -IgnorePid $IgnorePid)
    }

    $first = & $runProbe
    if (-not [bool]$first.IsBlocked) {
        return $first
    }
    if ($ConfirmRetryMs -gt 0) {
        if ($null -ne $SleepScript) {
            & $SleepScript $ConfirmRetryMs
        } else {
            Start-Sleep -Milliseconds $ConfirmRetryMs
        }
        return (& $runProbe)
    }
    return $first
}

function Invoke-CpForceForegroundWindow {
    param(
        [IntPtr]$Hwnd,
        [int]$MaxAttempts = 3,
        [int]$RetryDelayMs = 400,
        [scriptblock]$IsValidWindowScript = $null,
        [scriptblock]$IsForegroundScript = $null,
        [scriptblock]$IsResponsiveScript = $null,
        [scriptblock]$UipiProbeScript = $null,
        [scriptblock]$TryActivateScript = $null,
        [scriptblock]$SleepScript = $null,
        [switch]$Detailed
    )
    $hasCallbacks = ($null -ne $IsValidWindowScript) -or ($null -ne $IsForegroundScript) -or ($null -ne $IsResponsiveScript) -or ($null -ne $UipiProbeScript) -or ($null -ne $TryActivateScript) -or ($null -ne $SleepScript)
    if (-not $hasCallbacks) {
        if ($Hwnd -eq [IntPtr]::Zero) {
            if ($Detailed) {
                return [pscustomobject]@{
                    Succeeded   = $false
                    Attempts    = 0
                    RetrySleeps = 0
                    Reason      = 'zero_hwnd'
                    UipiInfo    = $null
                }
            }
            return $false
        }
        $null = [CpGitlNativeV1]::SetProcessDPIAware()
        if (-not $Detailed) {
            return [CpGitlNativeV1]::ForceForegroundWindow($Hwnd, $MaxAttempts, $RetryDelayMs)
        }
        $resNative = [CpGitlNativeV1]::ForceForegroundWindowDetailed($Hwnd, $MaxAttempts, $RetryDelayMs)
        return [pscustomobject]@{
            Succeeded   = [bool]$resNative.Succeeded
            Attempts    = [int]$resNative.Attempts
            RetrySleeps = [int]$resNative.RetrySleeps
            Reason      = [string]$resNative.Reason
            UipiInfo    = (ConvertFrom-CpForegroundUipiInfo -Info $resNative.UipiInfo)
        }
    }

    $fnValid = if ($null -ne $IsValidWindowScript) {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [bool](& $IsValidWindowScript $w) }
    } else {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [CpGitlNativeV1]::IsWindow($w) }
    }
    $fnFg = if ($null -ne $IsForegroundScript) {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [bool](& $IsForegroundScript $w) }
    } else {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) ([CpGitlNativeV1]::GetForegroundWindow() -eq $w) }
    }
    $fnResp = if ($null -ne $IsResponsiveScript) {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [bool](& $IsResponsiveScript $w) }
    } else {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [CpGitlNativeV1]::IsWindowResponsive($w) }
    }
    $fnUipi = if ($null -ne $UipiProbeScript) {
        [Func[IntPtr, CpForegroundUipiInfo]]{
            param([IntPtr]$w)
            $rawU = & $UipiProbeScript $w
            return (ConvertTo-CpForegroundUipiInfo -InputObject $rawU -IgnorePid 0)
        }
    } else {
        [Func[IntPtr, CpForegroundUipiInfo]]{
            param([IntPtr]$w)
            return [CpGitlNativeV1]::InspectForegroundWindowUipiForWindow($w)
        }
    }
    $fnAct = if ($null -ne $TryActivateScript) {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [bool](& $TryActivateScript $w) }
    } else {
        [Func[IntPtr, bool]]{ param([IntPtr]$w) [CpGitlNativeV1]::TryActivateWindowOnce($w) }
    }
    $fnSleep = if ($null -ne $SleepScript) {
        [Action[int]]{ param([int]$ms) & $SleepScript $ms }
    } else {
        [Action[int]]{ param([int]$ms) [System.Threading.Thread]::Sleep($ms) }
    }

    $res = [CpGitlNativeV1]::ForceForegroundWindowWithCallbacks($Hwnd, $MaxAttempts, $RetryDelayMs, $fnValid, $fnFg, $fnResp, $fnUipi, $fnAct, $fnSleep)
    if ($Detailed) {
        return [pscustomobject]@{
            Succeeded   = [bool]$res.Succeeded
            Attempts    = [int]$res.Attempts
            RetrySleeps = [int]$res.RetrySleeps
            Reason      = [string]$res.Reason
            UipiInfo    = (ConvertFrom-CpForegroundUipiInfo -Info $res.UipiInfo)
        }
    }
    return [bool]$res.Succeeded
}

function Send-CpSpacePulse {
    param(
        [IntPtr]$Hwnd,
        [bool]$TryActivate = $true
    )
    if ($Hwnd -eq [IntPtr]::Zero) { return $false }
    return [CpGitlNativeV1]::SendSpacePulse($Hwnd, $TryActivate)
}

function Send-CpKeyPulse {
    param(
        [IntPtr]$Hwnd,
        [uint16]$Vk,
        [uint16]$Scan,
        [bool]$IsExtended = $false,
        [bool]$TryActivate = $true
    )
    if ($Hwnd -eq [IntPtr]::Zero) { return $false }
    return [CpGitlNativeV1]::SendKeyPulse($Hwnd, $Vk, $Scan, $IsExtended, $TryActivate)
}

function Capture-CpGameWindowPng {
    param(
        [IntPtr]$Hwnd,
        [Parameter(Mandatory = $true)][string]$OutPath,
        [int]$MaxAttempts = 6,
        [int]$SleepMs = 250
    )
    if ($Hwnd -eq [IntPtr]::Zero) { return $false }
    return [CpGitlNativeV1]::CaptureWindowPng($Hwnd, $OutPath, $MaxAttempts, $SleepMs)
}

$script:CpAutoSkipSpaceDefaultState = @{
    LastSpacePulseUtc  = [DateTime]::MinValue
    SimStalledSinceUtc = [DateTime]::MinValue
}

function Invoke-CpAutoSkipSpaceIfNeeded {
    param(
        [string]$ReadyPath = '',
        [string]$ModDir = '',
        [IntPtr]$Hwnd = [IntPtr]::Zero,
        [int]$TargetPid = 0,
        [string]$GameProcessName = 'Cyberpunk2077',
        [bool]$AllowLoadingSkipPulse = $false,
        [DateTime]$BootStartUtc = [DateTime]::MinValue,
        [bool]$TryActivate = $true,
        [double]$ThrottleSeconds = 1.5,
        [double]$SimStallSeconds = 3.0,
        [double]$BootFallbackSeconds = 8.0,
        [DateTime]$NowUtc = [DateTime]::MinValue,
        [System.Collections.IDictionary]$State = $null,
        [scriptblock]$SendPulseScript = $null,
        [scriptblock]$ResolveHwndScript = $null
    )
    $effNowUtc = if ($NowUtc -eq [DateTime]::MinValue) {
        [DateTime]::UtcNow
    } elseif ($NowUtc.Kind -eq [DateTimeKind]::Local) {
        $NowUtc.ToUniversalTime()
    } else {
        $NowUtc
    }

    $effBootUtc = if ($BootStartUtc -eq [DateTime]::MinValue) {
        [DateTime]::MinValue
    } elseif ($BootStartUtc.Kind -eq [DateTimeKind]::Local) {
        $BootStartUtc.ToUniversalTime()
    } else {
        $BootStartUtc
    }

    $effThrottleSec = [Math]::Max(0.0, $ThrottleSeconds)
    $effSimStallSec = [Math]::Max(0.0, $SimStallSeconds)
    $effBootFallbackSec = [Math]::Max(0.0, $BootFallbackSeconds)

    if ($null -eq $State) {
        if ($null -eq $script:CpAutoSkipSpaceDefaultState) {
            $script:CpAutoSkipSpaceDefaultState = @{
                LastSpacePulseUtc  = [DateTime]::MinValue
                SimStalledSinceUtc = [DateTime]::MinValue
            }
        }
        $effState = $script:CpAutoSkipSpaceDefaultState
    } else {
        $effState = $State
        if (-not $effState.Contains('LastSpacePulseUtc') -or $null -eq $effState['LastSpacePulseUtc']) {
            $effState['LastSpacePulseUtc'] = [DateTime]::MinValue
        }
        if (-not $effState.Contains('SimStalledSinceUtc') -or $null -eq $effState['SimStalledSinceUtc']) {
            $effState['SimStalledSinceUtc'] = [DateTime]::MinValue
        }
    }

    $effReadyPath = $ReadyPath
    if ([string]::IsNullOrWhiteSpace($effReadyPath) -and (-not [string]::IsNullOrWhiteSpace($ModDir))) {
        $effReadyPath = Join-Path $ModDir 'gitl_ready.json'
    }

    $readStatus = 'Missing'
    $readyObj = $null
    if (-not [string]::IsNullOrWhiteSpace($effReadyPath)) {
        $readRes = Read-CpJsonShared -Path $effReadyPath
        $readStatus = [string]$readRes.Status
        $readyObj = $readRes.Value
    }

    $needsSpace = $false
    $triggerReason = ''

    if ($readStatus -eq 'Ok') {
        $simAdvancing = [bool](Get-CpJsonProp $readyObj 'simAdvancing' $false)
        $onMainMenu   = [bool](Get-CpJsonProp $readyObj 'onMainMenu' $false)

        # Gate strictly on (!simAdvancing && !onMainMenu); NEVER gate on inMenu
        # (Patch 2.51 reports UI_System.IsInMenu == true on save-load briefing screens).
        if ($simAdvancing) {
            $effState['SimStalledSinceUtc'] = [DateTime]::MinValue
            return [pscustomobject]@{
                NeedsSpace = $false
                Attempted  = $false
                Sent       = $false
                Reason     = 'sim_advancing'
            }
        }
        if ($onMainMenu) {
            $effState['SimStalledSinceUtc'] = [DateTime]::MinValue
            return [pscustomobject]@{
                NeedsSpace = $false
                Attempted  = $false
                Sent       = $false
                Reason     = 'on_main_menu'
            }
        }

        $inEngagement     = [bool](Get-CpJsonProp $readyObj 'inEngagement' $false)
        $inInitUser       = [bool](Get-CpJsonProp $readyObj 'inInitUser' $false)
        $loadingSkipReady = [bool](Get-CpJsonProp $readyObj 'loadingSkipReady' $false)
        $inInitialLoading = [bool](Get-CpJsonProp $readyObj 'inInitialLoading' $false)
        $isPreGame        = [bool](Get-CpJsonProp $readyObj 'isPreGame' $false)

        $simStalled = $false
        if (-not $isPreGame) {
            $stalledSince = [DateTime]$effState['SimStalledSinceUtc']
            if ($stalledSince -eq [DateTime]::MinValue) {
                $effState['SimStalledSinceUtc'] = $effNowUtc
            } elseif (($effNowUtc - $stalledSince).TotalSeconds -ge $effSimStallSec) {
                $simStalled = $true
            }
        } else {
            $effState['SimStalledSinceUtc'] = [DateTime]::MinValue
        }

        if ($inEngagement) {
            $needsSpace = $true
            $triggerReason = 'in_engagement'
        } elseif ($inInitUser) {
            $needsSpace = $true
            $triggerReason = 'in_init_user'
        } elseif ($loadingSkipReady) {
            $needsSpace = $true
            $triggerReason = 'loading_skip_ready'
        } elseif ($inInitialLoading) {
            $needsSpace = $true
            $triggerReason = 'in_initial_loading'
        } elseif ($AllowLoadingSkipPulse -and (-not $isPreGame)) {
            $needsSpace = $true
            $triggerReason = 'allow_loading_skip_post_pregame'
        } elseif ($simStalled) {
            $needsSpace = $true
            $triggerReason = 'sim_stalled'
        } elseif ($AllowLoadingSkipPulse -and $isPreGame -and ($effBootUtc -ne [DateTime]::MinValue) -and (($effNowUtc - $effBootUtc).TotalSeconds -ge $effBootFallbackSec)) {
            $needsSpace = $true
            $triggerReason = 'boot_fallback_pregame'
        }

        if (-not $needsSpace) {
            return [pscustomobject]@{
                NeedsSpace = $false
                Attempted  = $false
                Sent       = $false
                Reason     = 'no_trigger'
            }
        }
    } elseif ($readStatus -eq 'Missing') {
        if ($AllowLoadingSkipPulse -and ($effBootUtc -ne [DateTime]::MinValue) -and (($effNowUtc - $effBootUtc).TotalSeconds -ge $effBootFallbackSec)) {
            $needsSpace = $true
            $triggerReason = 'boot_fallback_missing_ready'
        } else {
            return [pscustomobject]@{
                NeedsSpace = $false
                Attempted  = $false
                Sent       = $false
                Reason     = 'ready_missing'
            }
        }
    } else {
        return [pscustomobject]@{
            NeedsSpace = $false
            Attempted  = $false
            Sent       = $false
            Reason     = 'ready_read_transient'
        }
    }

    $lastPulseUtc = [DateTime]$effState['LastSpacePulseUtc']
    if (($lastPulseUtc -ne [DateTime]::MinValue) -and (($effNowUtc - $lastPulseUtc).TotalSeconds -lt $effThrottleSec)) {
        return [pscustomobject]@{
            NeedsSpace = $true
            Attempted  = $false
            Sent       = $false
            Reason     = 'throttled'
        }
    }

    $targetHwnd = $Hwnd
    if ($targetHwnd -eq [IntPtr]::Zero) {
        if ($null -ne $ResolveHwndScript) {
            $targetHwnd = ConvertTo-CpIntPtr (& $ResolveHwndScript $TargetPid $GameProcessName)
        } elseif ($TargetPid -gt 0) {
            $p = Get-Process -Id $TargetPid -ErrorAction SilentlyContinue
            if ($null -ne $p -and $p.MainWindowHandle -ne [IntPtr]::Zero) {
                $targetHwnd = $p.MainWindowHandle
            }
        } else {
            $p = Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue |
                Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
                Select-Object -First 1
            if ($null -ne $p) {
                $targetHwnd = $p.MainWindowHandle
            }
        }
    }

    if ($targetHwnd -eq [IntPtr]::Zero) {
        return [pscustomobject]@{
            NeedsSpace = $true
            Attempted  = $false
            Sent       = $false
            Reason     = 'no_window'
        }
    }

    $effState['LastSpacePulseUtc'] = $effNowUtc
    $sent = $false
    if ($null -ne $SendPulseScript) {
        $sent = [bool](& $SendPulseScript $targetHwnd $TryActivate)
    } else {
        $sent = [bool](Send-CpSpacePulse -Hwnd $targetHwnd -TryActivate $TryActivate)
    }

    $finalReason = if ($sent) { $triggerReason } else { ("send_failed:{0}" -f $triggerReason) }
    return [pscustomobject]@{
        NeedsSpace = $true
        Attempted  = $true
        Sent       = $sent
        Reason     = $finalReason
    }
}

function New-CpContactSheetPng {
    param(
        [Parameter(Mandatory = $true)][string]$ImageDir,
        [int]$MinScreenshots = 4,
        [int]$MaxTilesPerSheet = 9,
        [int]$MaxBytes = 2000000,
        [string]$SheetPrefix = 'contact_sheet_'
    )
    $created = New-Object 'System.Collections.Generic.List[string]'
    if ([string]::IsNullOrWhiteSpace($ImageDir) -or (-not [System.IO.Directory]::Exists($ImageDir))) {
        return [string[]]$created.ToArray()
    }
    if ($MinScreenshots -lt 1) { $MinScreenshots = 1 }
    if ($MaxTilesPerSheet -lt 1) { $MaxTilesPerSheet = 1 }
    if ($MaxBytes -lt 100000) { $MaxBytes = 100000 }
    if ([string]::IsNullOrWhiteSpace($SheetPrefix)) { $SheetPrefix = 'contact_sheet_' }

    $prefixRx = '^' + [regex]::Escape($SheetPrefix) + '.*\.png$'
    $allPngs = @(Get-ChildItem -LiteralPath $ImageDir -Filter '*.png' -File -ErrorAction SilentlyContinue | Sort-Object Name)

    # Remove pre-existing contact sheets first so re-runs are idempotent and never self-stitch
    foreach ($pf in $allPngs) {
        if ($pf.Name -imatch $prefixRx) {
            try { $null = Remove-CpFileWithRetry -Path $pf.FullName -MaxAttempts 6 -DelayStepMs 100 } catch {}
        }
    }

    $rawFiles = @($allPngs | Where-Object { $_.Name -inotmatch $prefixRx })
    if ($rawFiles.Count -lt $MinScreenshots) {
        return [string[]]$created.ToArray()
    }

    $pad = 8
    $gap = 8
    $slotW = 640
    $slotH = 360
    $labelH = 30
    $cellW = $slotW
    $cellH = $labelH + $slotH

    $bgColor = [System.Drawing.Color]::FromArgb(18, 20, 24)
    $barColor = [System.Drawing.Color]::FromArgb(28, 32, 40)
    $slotBgColor = [System.Drawing.Color]::FromArgb(10, 12, 16)
    $borderColor = [System.Drawing.Color]::FromArgb(72, 80, 96)
    $textColor = [System.Drawing.Color]::FromArgb(242, 246, 252)

    $pageNum = 0
    for ($startIdx = 0; $startIdx -lt $rawFiles.Count; $startIdx += $MaxTilesPerSheet) {
        $pageNum++
        $endIdx = [Math]::Min($rawFiles.Count - 1, $startIdx + $MaxTilesPerSheet - 1)
        $pageCount = ($endIdx - $startIdx) + 1

        if ($pageCount -le 1) {
            $cols = 1; $rows = 1
        } elseif ($pageCount -eq 2) {
            $cols = 2; $rows = 1
        } elseif ($pageCount -eq 3) {
            $cols = 3; $rows = 1
        } elseif ($pageCount -eq 4) {
            $cols = 2; $rows = 2
        } elseif ($pageCount -le 6) {
            $cols = 3; $rows = 2
        } elseif ($pageCount -le 9) {
            $cols = 3; $rows = 3
        } else {
            $cols = [int][Math]::Ceiling([Math]::Sqrt($pageCount))
            $rows = [int][Math]::Ceiling($pageCount / [double]$cols)
        }

        $canvasW = ($pad * 2) + ($cols * $cellW) + (($cols - 1) * $gap)
        $canvasH = ($pad * 2) + ($rows * $cellH) + (($rows - 1) * $gap)

        $sheetName = "{0}{1:D2}.png" -f $SheetPrefix, $pageNum
        $sheetPath = Join-Path $ImageDir $sheetName

        $canvas = $null
        $g = $null
        $barBrush = $null
        $slotBrush = $null
        $textBrush = $null
        $borderPen = $null
        $font = $null
        $strFmt = $null
        $finalBytes = $null

        try {
            $canvas = New-Object System.Drawing.Bitmap($canvasW, $canvasH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g = [System.Drawing.Graphics]::FromImage($canvas)
            $g.Clear($bgColor)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
            $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit

            $barBrush = New-Object System.Drawing.SolidBrush($barColor)
            $slotBrush = New-Object System.Drawing.SolidBrush($slotBgColor)
            $textBrush = New-Object System.Drawing.SolidBrush($textColor)
            $borderPen = New-Object System.Drawing.Pen($borderColor, 1.0)
            try {
                $font = New-Object System.Drawing.Font('Consolas', 11.0, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Point)
            } catch {
                $font = New-Object System.Drawing.Font([System.Drawing.FontFamily]::GenericMonospace, 11.0, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Point)
            }
            $strFmt = New-Object System.Drawing.StringFormat
            $strFmt.Alignment = [System.Drawing.StringAlignment]::Near
            $strFmt.LineAlignment = [System.Drawing.StringAlignment]::Center
            $strFmt.Trimming = [System.Drawing.StringTrimming]::EllipsisCharacter
            $strFmt.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap

            for ($t = 0; $t -lt $pageCount; $t++) {
                $rawFile = $rawFiles[$startIdx + $t]
                $globalNum = $startIdx + $t + 1
                $col = $t % $cols
                $row = [int][Math]::Floor($t / [double]$cols)
                $cx = $pad + ($col * ($cellW + $gap))
                $cy = $pad + ($row * ($cellH + $gap))

                # Label header bar
                $g.FillRectangle($barBrush, $cx, $cy, $cellW, $labelH)
                $stem = [System.IO.Path]::GetFileNameWithoutExtension($rawFile.Name)
                $labelText = "[#{0}] {1}" -f $globalNum, $stem
                $labelRect = New-Object System.Drawing.RectangleF(([single]($cx + 6)), ([single]$cy), ([single]($cellW - 12)), ([single]$labelH))
                $g.DrawString($labelText, $font, $textBrush, $labelRect, $strFmt)

                # Image slot background
                $slotY = $cy + $labelH
                $g.FillRectangle($slotBrush, $cx, $slotY, $slotW, $slotH)

                # Decode raw PNG from memory so source file is never locked on disk
                $srcMs = $null
                $srcImg = $null
                try {
                    $rawBytes = [System.IO.File]::ReadAllBytes($rawFile.FullName)
                    $srcMs = New-Object System.IO.MemoryStream(,$rawBytes)
                    $srcImg = [System.Drawing.Image]::FromStream($srcMs)
                    if ($srcImg.Width -gt 0 -and $srcImg.Height -gt 0) {
                        $scale = [Math]::Min($slotW / [double]$srcImg.Width, $slotH / [double]$srcImg.Height)
                        $drawW = [Math]::Max(1, [int][Math]::Round($srcImg.Width * $scale))
                        $drawH = [Math]::Max(1, [int][Math]::Round($srcImg.Height * $scale))
                        $drawX = $cx + [int][Math]::Floor(($slotW - $drawW) / 2.0)
                        $drawY = $slotY + [int][Math]::Floor(($slotH - $drawH) / 2.0)
                        $dstRect = New-Object System.Drawing.Rectangle($drawX, $drawY, $drawW, $drawH)
                        $g.DrawImage($srcImg, $dstRect)
                    }
                } finally {
                    if ($null -ne $srcImg) { $srcImg.Dispose() }
                    if ($null -ne $srcMs) { $srcMs.Dispose() }
                }

                # Cell border and header divider
                $g.DrawLine($borderPen, $cx, $slotY, ($cx + $cellW - 1), $slotY)
                $g.DrawRectangle($borderPen, $cx, $cy, ($cellW - 1), ($cellH - 1))
            }

            $g.Dispose()
            $g = $null

            # Encode PNG to memory and iteratively downscale if >= MaxBytes
            $curBmp = $canvas
            $canvas = $null
            try {
                for ($iter = 0; $iter -lt 8; $iter++) {
                    $encMs = New-Object System.IO.MemoryStream
                    try {
                        $curBmp.Save($encMs, [System.Drawing.Imaging.ImageFormat]::Png)
                        $finalBytes = $encMs.ToArray()
                    } finally {
                        $encMs.Dispose()
                    }
                    if ($finalBytes.Length -lt $MaxBytes) {
                        break
                    }
                    $nextW = [int][Math]::Round($curBmp.Width * 0.82)
                    $nextH = [int][Math]::Round($curBmp.Height * 0.82)
                    if ($nextW -lt 320 -or $nextH -lt 200) {
                        break
                    }
                    $scaledBmp = New-Object System.Drawing.Bitmap($nextW, $nextH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                    $sg = [System.Drawing.Graphics]::FromImage($scaledBmp)
                    try {
                        $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                        $sg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                        $sg.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                        $sg.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
                        $sg.DrawImage($curBmp, 0, 0, $nextW, $nextH)
                    } finally {
                        $sg.Dispose()
                    }
                    $curBmp.Dispose()
                    $curBmp = $scaledBmp
                }
            } finally {
                if ($null -ne $curBmp) { $curBmp.Dispose() }
            }

            if ($null -ne $finalBytes -and $finalBytes.Length -gt 0) {
                $tmpSheet = "{0}.tmp.{1}.{2}" -f $sheetPath, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
                try {
                    [System.IO.File]::WriteAllBytes($tmpSheet, $finalBytes)
                    if ([System.IO.File]::Exists($sheetPath)) {
                        [System.IO.File]::Replace($tmpSheet, $sheetPath, $null)
                    } else {
                        [System.IO.File]::Move($tmpSheet, $sheetPath)
                    }
                } finally {
                    if ([System.IO.File]::Exists($tmpSheet)) {
                        try { [System.IO.File]::Delete($tmpSheet) } catch {}
                    }
                }
                $created.Add($sheetName) | Out-Null
            }
        } finally {
            if ($null -ne $strFmt) { $strFmt.Dispose() }
            if ($null -ne $font) { $font.Dispose() }
            if ($null -ne $borderPen) { $borderPen.Dispose() }
            if ($null -ne $textBrush) { $textBrush.Dispose() }
            if ($null -ne $slotBrush) { $slotBrush.Dispose() }
            if ($null -ne $barBrush) { $barBrush.Dispose() }
            if ($null -ne $g) { $g.Dispose() }
            if ($null -ne $canvas) { $canvas.Dispose() }
        }
    }

    return [string[]]$created.ToArray()
}

function Invoke-CpPruneSaveBackups {
    param(
        [string]$BackupsDir,
        [string]$JournalPath = '',
        [int]$KeepLatest = 8,
        [string[]]$ProtectPaths = @()
    )
    $deleted = 0
    if ([string]::IsNullOrWhiteSpace($BackupsDir) -or -not [System.IO.Directory]::Exists($BackupsDir)) {
        return $deleted
    }
    $protected = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($pp in @($ProtectPaths)) {
        if (-not [string]::IsNullOrWhiteSpace($pp)) {
            $protected.Add([System.IO.Path]::GetFullPath($pp)) | Out-Null
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($JournalPath)) {
        $jRes = Read-CpJsonShared -Path $JournalPath
        if ($jRes.Status -eq 'Ok') {
            $jZip = [string](Get-CpJsonProp $jRes.Value 'backupZipPath' '')
            if (-not [string]::IsNullOrWhiteSpace($jZip)) {
                $protected.Add([System.IO.Path]::GetFullPath($jZip)) | Out-Null
            }
        } elseif ($jRes.Status -ne 'Missing') {
            # Fail-closed on corrupt/unreadable active_save_journal.json
            return 0
        }
    }
    $zips = @(Get-ChildItem -LiteralPath $BackupsDir -Filter '*.zip' -File -ErrorAction SilentlyContinue |
        Sort-Object -Property @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true }, @{ Expression = { $_.Name }; Descending = $true })
    $kept = 0
    foreach ($z in $zips) {
        $fullPath = [System.IO.Path]::GetFullPath($z.FullName)
        if ($kept -lt $KeepLatest) {
            $kept++
            continue
        }
        if ($protected.Contains($fullPath)) {
            continue
        }
        try {
            [System.IO.File]::Delete($fullPath)
            $deleted++
        } catch {}
    }
    return $deleted
}

function Assert-CpHumanSaveGuardSafe {
    param(
        [Parameter(Mandatory = $true)][object]$JournalObj,
        [Parameter(Mandatory = $true)][string]$SavedGamesDirNorm,
        [Parameter(Mandatory = $true)][string]$BrokerStateDir,
        [bool]$WitnessedManagedCleanup = $false
    )
    $runStartTicks = [int64](Get-CpJsonProp $JournalObj 'runStartUtcTicks' 0)
    if ($runStartTicks -le 0) { return }

    $haFile = Join-Path $BrokerStateDir 'human_activity.json'
    $haRes = Read-CpJsonShared -Path $haFile
    if ($haRes.Status -eq 'Ok') {
        $lastUnm = [int64](Get-CpJsonProp $haRes.Value 'last_seen_unmanaged_utc_ticks' 0)
        if ($lastUnm -ge $runStartTicks) {
            throw "HUMAN_SAVE_GUARD: human_activity.json recorded unmanaged session ($lastUnm >= runStartUtcTicks $runStartTicks). Refusing save-journal replay."
        }
    } elseif ($haRes.Status -ne 'Missing') {
        throw "HUMAN_SAVE_GUARD: failed to read human_activity.json ($($haRes.Status), fail-closed): $($haRes.Error)"
    }

    if ($WitnessedManagedCleanup) { return }

    $runMaxEndTicks = [int64](Get-CpJsonProp $JournalObj 'runMaxEndUtcTicks' 0)
    $jRunId = [string](Get-CpJsonProp $JournalObj 'runId' '')
    $matchedExitTicks = [int64]0
    $lmeFile = Join-Path $BrokerStateDir 'last_managed_exit.json'
    if (-not [string]::IsNullOrWhiteSpace($jRunId)) {
        $lmeRes = Read-CpJsonShared -Path $lmeFile
        if ($lmeRes.Status -eq 'Ok') {
            $lmeRun = [string](Get-CpJsonProp $lmeRes.Value 'run_id' '')
            $lmeEx  = [int64](Get-CpJsonProp $lmeRes.Value 'exit_utc_ticks' 0)
            if ($lmeRun -eq $jRunId -and $lmeEx -gt 0) { $matchedExitTicks = $lmeEx }
        }
    }

    if ([System.IO.Directory]::Exists($SavedGamesDirNorm)) {
        foreach ($sd in @(Get-ChildItem -LiteralPath $SavedGamesDirNorm -Directory -ErrorAction SilentlyContinue)) {
            if ($sd.Name -match '^ManualSave-9\d\d$') { continue }
            $isVol = ($sd.Name -match '^(AutoSave|QuickSave|PointOfNoReturnSave|EndGameSave)-\d+$')
            $newest = Get-CpSaveDirNewestWriteUtcTicks -DirPath $sd.FullName
            if (-not $isVol) {
                if ($newest -gt $runStartTicks) {
                    throw "HUMAN_SAVE_GUARD: non-volatile save '$($sd.Name)' modified after runStartUtcTicks ($newest > $runStartTicks). Refusing orphaned save-journal replay."
                }
            } else {
                if ($runMaxEndTicks -gt 0 -and $newest -gt $runMaxEndTicks) {
                    throw "HUMAN_SAVE_GUARD: volatile save '$($sd.Name)' modified after runMaxEndUtcTicks ($newest > $runMaxEndTicks). Refusing orphaned save-journal replay."
                }
                if ($matchedExitTicks -gt 0 -and $newest -gt ($matchedExitTicks + 50000000L)) {
                    throw "HUMAN_SAVE_GUARD: volatile save '$($sd.Name)' modified >5s after managed exit ($newest > $matchedExitTicks). Refusing orphaned save-journal replay."
                }
            }
        }
    }
}

function Invoke-CpSaveJournalRecovery {
    param(
        [Parameter(Mandatory = $true)][string]$JournalPath,
        [string]$ExpectedSavedGamesDir = '',
        [string]$BrokerStateDir = '',
        [bool]$GameIsRunning = $false,
        [bool]$WitnessedManagedCleanup = $false,
        [switch]$OnlyRestoreModifiedPreExisting,
        [switch]$ThrowOnGameRunning,
        [string]$BackupsDir = '',
        [int]$KeepBackupZips = -1
    )
    if (-not [System.IO.File]::Exists($JournalPath)) {
        return [ordered]@{ Recovered = $false; Reason = 'NoJournal' }
    }
    if ($GameIsRunning) {
        if ($ThrowOnGameRunning) {
            throw 'Refusing save-journal recovery while Cyberpunk2077 is running.'
        }
        return [ordered]@{ Recovered = $false; Reason = 'GameAlivePreserved' }
    }

    if ([string]::IsNullOrWhiteSpace($BrokerStateDir)) {
        $BrokerStateDir = (Resolve-CpBrokerPaths).StateDir
    }

    $jRes = Read-CpJsonShared -Path $JournalPath
    if ($jRes.Status -eq 'Missing') {
        return [ordered]@{ Recovered = $false; Reason = 'NoJournal' }
    }
    if ($jRes.Status -ne 'Ok') {
        throw "Fail-closed save journal recovery: failed to read '$JournalPath' ($($jRes.Status)): $($jRes.Error)"
    }
    $jObj = $jRes.Value
    $schema = [int](Get-CpJsonProp $jObj 'schemaVersion' 0)
    if ($null -eq $jObj -or $schema -ne 1) {
        throw "Fail-closed save journal recovery: invalid or missing schemaVersion (expected 1) in '$JournalPath'."
    }
    $targetDir = [string](Get-CpJsonProp $jObj 'savedGamesDir' '')
    $stagedSlotName = [string](Get-CpJsonProp $jObj 'stagedSlotName' '')
    $stagedDir = [string](Get-CpJsonProp $jObj 'stagedSlotDir' '')
    $backupZip = [string](Get-CpJsonProp $jObj 'backupZipPath' '')
    $runStartTicks = [int64](Get-CpJsonProp $jObj 'runStartUtcTicks' 0)

    if ([string]::IsNullOrWhiteSpace($targetDir)) {
        throw "Fail-closed save journal recovery: empty savedGamesDir in '$JournalPath'."
    }
    $targetDirNorm = Normalize-CpFullDir $targetDir
    if (-not [string]::IsNullOrWhiteSpace($ExpectedSavedGamesDir)) {
        $expectedNorm = Normalize-CpFullDir $ExpectedSavedGamesDir
        if (-not $targetDirNorm.Equals($expectedNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Fail-closed save journal recovery: savedGamesDir '$targetDirNorm' does not match expected '$expectedNorm'."
        }
    }
    if ($stagedSlotName -notmatch '^ManualSave-9\d\d$') {
        throw "Fail-closed save journal recovery: invalid stagedSlotName '$stagedSlotName' (must match ^ManualSave-9\d\d$)."
    }
    if ([string]::IsNullOrWhiteSpace($stagedDir)) {
        throw "Fail-closed save journal recovery: empty stagedSlotDir in '$JournalPath'."
    }
    $stagedDirNorm = Normalize-CpFullDir $stagedDir
    $stagedParentNorm = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($stagedDirNorm))
    $stagedLeaf = [System.IO.Path]::GetFileName($stagedDirNorm)
    if (-not $stagedParentNorm.Equals($targetDirNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
        -not $stagedLeaf.Equals($stagedSlotName, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Fail-closed save journal recovery: stagedSlotDir '$stagedDirNorm' is not strict direct child '$stagedSlotName' of '$targetDirNorm'."
    }

    $stagedDirsToRemove = New-Object System.Collections.Generic.List[string]
    $stagedSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if ($stagedSeen.Add($stagedDirNorm)) {
        $stagedDirsToRemove.Add($stagedDirNorm) | Out-Null
    }
    $extraStagedRaw = Get-CpJsonProp $jObj 'stagedSlotDirs' $null
    if ($null -ne $extraStagedRaw) {
        foreach ($extraEntry in @($extraStagedRaw)) {
            $extraStr = [string]$extraEntry
            if ([string]::IsNullOrWhiteSpace($extraStr)) { continue }
            $extraNorm = Normalize-CpFullDir $extraStr
            $extraParentNorm = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($extraNorm))
            $extraLeaf = [System.IO.Path]::GetFileName($extraNorm)
            if (-not $extraParentNorm.Equals($targetDirNorm, [System.StringComparison]::OrdinalIgnoreCase) -or
                ($extraLeaf -notmatch '^ManualSave-9\d\d$')) {
                throw "Fail-closed save journal recovery: stagedSlotDirs entry '$extraNorm' is not strict direct ManualSave-9xx child of '$targetDirNorm'."
            }
            if ($stagedSeen.Add($extraNorm)) {
                $stagedDirsToRemove.Add($extraNorm) | Out-Null
            }
        }
    }

    Assert-CpHumanSaveGuardSafe -JournalObj $jObj -SavedGamesDirNorm $targetDirNorm -BrokerStateDir $BrokerStateDir -WitnessedManagedCleanup $WitnessedManagedCleanup

    $preSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($n in @(Get-CpJsonProp $jObj 'preExistingVolatileSaves' @())) {
        if (-not [string]::IsNullOrWhiteSpace([string]$n)) {
            $preSet.Add([string]$n) | Out-Null
        }
    }

    $restoreList = New-Object System.Collections.Generic.List[string]
    $extractTmp = $null
    try {
        if (-not [string]::IsNullOrWhiteSpace($backupZip)) {
            if (-not [System.IO.File]::Exists($backupZip)) {
                throw "Fail-closed save journal recovery: backupZipPath '$backupZip' does not exist."
            }
            $zipInfo = New-Object System.IO.FileInfo($backupZip)
            if ($zipInfo.Length -le 0) {
                throw "Fail-closed save journal recovery: backupZipPath '$backupZip' is empty (0 bytes)."
            }
            $extractTmp = Join-Path $env:TEMP ("cp_gitl_ziprestore_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8)))
            $extractTmpPrefix = (Normalize-CpFullDir $extractTmp) + '\'
            $zipHandle = $null
            try {
                $zipHandle = [System.IO.Compression.ZipFile]::OpenRead($backupZip)
                if ($zipHandle.Entries.Count -eq 0) {
                    throw "Fail-closed save journal recovery: backupZipPath '$backupZip' has 0 entries."
                }
                foreach ($entry in $zipHandle.Entries) {
                    $destFull = [System.IO.Path]::GetFullPath((Join-Path $extractTmp $entry.FullName))
                    if (-not $destFull.StartsWith($extractTmpPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                        throw "Fail-closed save journal recovery: zip-slip entry '$($entry.FullName)' escapes extraction root."
                    }
                }
            } finally {
                if ($null -ne $zipHandle) { $zipHandle.Dispose() }
            }

            if ($OnlyRestoreModifiedPreExisting) {
                foreach ($preName in $preSet) {
                    $preDir = Join-Path $targetDirNorm $preName
                    if (-not [System.IO.Directory]::Exists($preDir)) {
                        $restoreList.Add($preName) | Out-Null
                    } elseif ($runStartTicks -gt 0) {
                        $newestTicks = Get-CpSaveDirNewestWriteUtcTicks -DirPath $preDir
                        if ($newestTicks -gt $runStartTicks) {
                            $restoreList.Add($preName) | Out-Null
                        }
                    }
                }
                if ($restoreList.Count -gt 0) {
                    [System.IO.Compression.ZipFile]::ExtractToDirectory($backupZip, $extractTmp)
                    foreach ($mName in $restoreList) {
                        $src = Join-Path $extractTmp $mName
                        if (-not [System.IO.Directory]::Exists($src)) {
                            throw "Fail-closed save journal recovery: expected pre-existing save '$mName' missing from backup zip '$backupZip'."
                        }
                    }
                }
            } else {
                [System.IO.Compression.ZipFile]::ExtractToDirectory($backupZip, $extractTmp)
                $extractedFiles = @(Get-ChildItem -LiteralPath $extractTmp -Recurse -File -ErrorAction SilentlyContinue)
                if ($extractedFiles.Count -le 0) {
                    throw "Fail-closed save journal recovery: backup zip extracted 0 files: '$backupZip'."
                }
                foreach ($restDir in @(Get-ChildItem -LiteralPath $extractTmp -Directory -ErrorAction SilentlyContinue)) {
                    $restoreList.Add($restDir.Name) | Out-Null
                }
            }
        }

        # All validations & extractions succeeded: mutate saves safely
        foreach ($mName in $restoreList) {
            $preDir = Join-Path $targetDirNorm $mName
            $src = Join-Path $extractTmp $mName
            if ([System.IO.Directory]::Exists($preDir)) {
                $null = Remove-CpDirectoryWithRetry -Path $preDir
            }
            Copy-Item -LiteralPath $src -Destination $preDir -Recurse -Force
        }

        if ([System.IO.Directory]::Exists($targetDirNorm)) {
            $volatileRegex = '^(AutoSave|QuickSave|PointOfNoReturnSave|EndGameSave)-\d+$'
            foreach ($vd in @(Get-ChildItem -LiteralPath $targetDirNorm -Directory -ErrorAction SilentlyContinue)) {
                if ($vd.Name -match $volatileRegex -and (-not $preSet.Contains($vd.Name))) {
                    $null = Remove-CpDirectoryWithRetry -Path $vd.FullName
                }
            }
        }

        $stagedRemoved = $true
        foreach ($sdRem in $stagedDirsToRemove) {
            if ([System.IO.Directory]::Exists($sdRem)) {
                if (-not (Remove-CpDirectoryWithRetry -Path $sdRem)) {
                    $stagedRemoved = $false
                }
            }
        }

        if ($stagedRemoved) {
            Remove-CpFileWithRetry -Path $JournalPath
            $jRunId = [string](Get-CpJsonProp $jObj 'runId' '')
            try {
                Write-CpLastManagedExit -RecordPath (Join-Path $BrokerStateDir 'last_managed_exit.json') -RunId $jRunId -SavesSettledUtcTicks ([int64][DateTime]::UtcNow.Ticks)
            } catch {
                Write-Warning ("Invoke-CpSaveJournalRecovery: Write-CpLastManagedExit failed: {0}" -f $_.Exception.Message)
            }
            if (-not [string]::IsNullOrWhiteSpace($BackupsDir) -and $KeepBackupZips -ge 0) {
                $null = Invoke-CpPruneSaveBackups -BackupsDir $BackupsDir -JournalPath $JournalPath -KeepLatest $KeepBackupZips
            }
        }
        return [ordered]@{ Recovered = $true; Reason = 'OK' }
    } finally {
        if (-not [string]::IsNullOrWhiteSpace($extractTmp) -and [System.IO.Directory]::Exists($extractTmp)) {
            try { Remove-Item -LiteralPath $extractTmp -Recurse -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
}

# ---------------------------------------------------------------------------
# Upgrade #5: Exclusive Edgerunners207*Dev CET Harness Lifecycle & Pruning
# ---------------------------------------------------------------------------
function Get-CpWarmSessionStatus {
    param(
        [string]$BrokerRoot = '',
        [string]$RepoName = ''
    )
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    $wsPath = $bp.WarmSessionPath
    $wsRes = Read-CpJsonShared -Path $wsPath
    if ($wsRes.Status -eq 'Missing') {
        return [ordered]@{
            exists      = $false
            isLive      = $false
            serverAlive = $false
            gameAlive   = $false
            repoMatches = $false
            sessionPath = $wsPath
            session     = $null
        }
    }
    if ($wsRes.Status -ne 'Ok') {
        return [ordered]@{
            exists      = $true
            isLive      = $false
            serverAlive = $false
            gameAlive   = $false
            repoMatches = $false
            sessionPath = $wsPath
            session     = $null
        }
    }
    $obj = $wsRes.Value
    $schema = [int](Get-CpJsonProp $obj 'schemaVersion' 0)
    $sPid   = [int](Get-CpJsonProp $obj 'serverPid' 0)
    $sTicks = [int64](Get-CpJsonProp $obj 'serverStartUtcTicks' 0)
    $gPid   = [int](Get-CpJsonProp $obj 'gamePid' 0)
    $gTicks = [int64](Get-CpJsonProp $obj 'gameStartUtcTicks' 0)
    $sRepo  = [string](Get-CpJsonProp $obj 'repoName' '')

    $serverAlive = ($schema -eq 1) -and ($sPid -gt 0) -and (Test-CpProcessAliveExact -TargetPid $sPid -ExpectedCreationTicks $sTicks)
    $gameAlive   = ($schema -eq 1) -and ($gPid -gt 0) -and (Test-CpProcessAliveExact -TargetPid $gPid -ExpectedCreationTicks $gTicks)
    $repoMatches = [string]::IsNullOrWhiteSpace($RepoName) -or $sRepo.Equals($RepoName, [System.StringComparison]::OrdinalIgnoreCase)

    return [ordered]@{
        exists      = $true
        isLive      = $serverAlive
        serverAlive = $serverAlive
        gameAlive   = $gameAlive
        repoMatches = $repoMatches
        sessionPath = $wsPath
        session     = $obj
    }
}

function Sync-CpExclusiveCetHarness {
    param(
        [Parameter(Mandatory = $true)][string]$GameDir,
        [Parameter(Mandatory = $true)][string]$SourceHarnessDir,
        [Parameter(Mandatory = $true)][string]$ActiveCetModName
    )
    if ($ActiveCetModName -notmatch '^Edgerunners207[0-9A-Za-z_]*Dev$') {
        throw "Invalid ActiveCetModName '$ActiveCetModName': must match ^Edgerunners207[0-9A-Za-z_]*Dev$."
    }
    $srcNorm = Normalize-CpFullDir $SourceHarnessDir
    $srcInit = Join-Path $srcNorm 'init.lua'
    if (-not [System.IO.File]::Exists($srcInit)) {
        throw "Missing worktree CET harness init.lua: $srcInit"
    }
    $gameNorm = Normalize-CpFullDir $GameDir
    $cetBase = Join-Path (Join-Path (Join-Path (Join-Path $gameNorm 'bin') 'x64') 'plugins') 'cyber_engine_tweaks'
    $modsDir = Join-Path $cetBase 'mods'
    if (-not [System.IO.Directory]::Exists($modsDir)) {
        [System.IO.Directory]::CreateDirectory($modsDir) | Out-Null
    }
    $modsDirNorm = Normalize-CpFullDir $modsDir
    $dstDir = Normalize-CpFullDir (Join-Path $modsDirNorm $ActiveCetModName)
    $dstParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($dstDir))
    if (-not $dstParent.Equals($modsDirNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path safety violation: '$dstDir' is not a direct child of '$modsDirNorm'."
    }
    if (Test-CpIsReparsePoint -Path $dstDir) {
        throw "Path safety violation: '$dstDir' is a ReparsePoint."
    }

    # Purge sibling Edgerunners207*Dev directories (never touch non-Edgerunners CET mods)
    foreach ($d in @(Get-ChildItem -LiteralPath $modsDirNorm -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($d.Name -match '^Edgerunners207[0-9A-Za-z_]*Dev$' -and (-not $d.Name.Equals($ActiveCetModName, [System.StringComparison]::OrdinalIgnoreCase))) {
            $dNorm = Normalize-CpFullDir $d.FullName
            $dParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($dNorm))
            if ($dParent.Equals($modsDirNorm, [System.StringComparison]::OrdinalIgnoreCase) -and (-not (Test-CpIsReparsePoint -Path $dNorm))) {
                $null = Remove-CpDirectoryWithRetry -Path $dNorm -MaxAttempts 6 -DelayMs 300
            }
        }
    }

    # Purge any leaked _cpdevkit_introskip_cetstash_* folders next to mods\
    $cetBaseNorm = Normalize-CpFullDir $cetBase
    foreach ($sd in @(Get-ChildItem -LiteralPath $cetBaseNorm -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($sd.Name -match '^_cpdevkit_introskip_cetstash_') {
            $sdNorm = Normalize-CpFullDir $sd.FullName
            $sdParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($sdNorm))
            if ($sdParent.Equals($cetBaseNorm, [System.StringComparison]::OrdinalIgnoreCase) -and (-not (Test-CpIsReparsePoint -Path $sdNorm))) {
                $null = Remove-CpDirectoryWithRetry -Path $sdNorm -MaxAttempts 5 -DelayMs 250
            }
        }
    }

    if (-not [System.IO.Directory]::Exists($dstDir)) {
        [System.IO.Directory]::CreateDirectory($dstDir) | Out-Null
    }
    $expectedLuaSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $srcLuaFiles = @(Get-ChildItem -LiteralPath $srcNorm -Filter '*.lua' -File -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName)
    foreach ($srcLua in $srcLuaFiles) {
        $relPath = $srcLua.FullName.Substring($srcNorm.Length + 1)
        $dstFile = Join-Path $dstDir $relPath
        $dstParentDir = [System.IO.Path]::GetDirectoryName($dstFile)
        if (-not [string]::IsNullOrWhiteSpace($dstParentDir) -and (-not [System.IO.Directory]::Exists($dstParentDir))) {
            [System.IO.Directory]::CreateDirectory($dstParentDir) | Out-Null
        }
        $tmpFile = "{0}.tmp.{1}.{2}" -f $dstFile, $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
        [System.IO.File]::Copy($srcLua.FullName, $tmpFile, $true)
        try {
            if ([System.IO.File]::Exists($dstFile)) {
                [System.IO.File]::Replace($tmpFile, $dstFile, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmpFile, $dstFile)
            }
        } finally {
            if ([System.IO.File]::Exists($tmpFile)) {
                try { [System.IO.File]::Delete($tmpFile) } catch {}
            }
        }
        [void]$expectedLuaSet.Add([System.IO.Path]::GetFullPath($dstFile))
    }
    # Prune stale .lua files under $dstDir not present in $srcNorm (preserve CET runtime files like db.sqlite3, *.log, config.json, live_debug.txt)
    foreach ($dstLua in @(Get-ChildItem -LiteralPath $dstDir -Filter '*.lua' -File -Recurse -ErrorAction SilentlyContinue)) {
        $dstLuaFull = [System.IO.Path]::GetFullPath($dstLua.FullName)
        if (-not $expectedLuaSet.Contains($dstLuaFull)) {
            $null = Remove-CpFileWithRetry -Path $dstLuaFull
        }
    }
    # Prune empty subdirectories under $dstDir (deepest first, never touching $dstDir itself)
    $dstSubDirs = @(Get-ChildItem -LiteralPath $dstDir -Directory -Recurse -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending)
    foreach ($subDir in $dstSubDirs) {
        try {
            $entries = @(Get-ChildItem -LiteralPath $subDir.FullName -Force -ErrorAction SilentlyContinue)
            if ($entries.Count -eq 0) {
                [System.IO.Directory]::Delete($subDir.FullName, $false)
            }
        } catch {}
    }
    foreach ($rpcName in @('gitl_cmd.json', 'gitl_result.json', 'gitl_ready.json', 'gitl_req.json', 'gitl_res.json', 'gitl_screenshot_req.json', 'gitl_screenshot_ack.json', 'gitl_input_req.json', 'gitl_input_ack.json')) {
        $rpcPath = Join-Path $dstDir $rpcName
        if ([System.IO.File]::Exists($rpcPath)) {
            Remove-CpFileWithRetry -Path $rpcPath
        }
    }
    return $dstDir
}

function Remove-CpAllDevCetHarnesses {
    param(
        [Parameter(Mandatory = $true)][string]$GameDir,
        [string]$ArchiveLogsToDir = '',
        [string]$BrokerRoot = '',
        [string]$GameProcessName = 'Cyberpunk2077',
        [int]$IgnoreServerPid = 0
    )
    $purged = New-Object System.Collections.Generic.List[string]
    $stashesPurged = New-Object System.Collections.Generic.List[string]
    $archivedLogs = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]

    $running = @(Get-Process -Name $GameProcessName -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        $msg = "Skipping Edgerunners207*Dev purge: process '$GameProcessName' is still running (PID $($running[0].Id))."
        Write-Warning $msg
        $warnings.Add($msg) | Out-Null
        return [ordered]@{
            Purged        = @()
            StashesPurged = @()
            ArchivedLogs  = @()
            Skipped       = $true
            Reason        = 'GameRunning'
            Warnings      = @($warnings)
        }
    }

    $wsStatus = Get-CpWarmSessionStatus -BrokerRoot $BrokerRoot
    if ($wsStatus.isLive) {
        $liveServerPid = [int](Get-CpJsonProp $wsStatus.session 'serverPid' 0)
        if ($IgnoreServerPid -le 0 -or $liveServerPid -ne $IgnoreServerPid) {
            $msg = "Skipping Edgerunners207*Dev purge: warm GITL session is live (serverPid=$liveServerPid)."
            Write-Warning $msg
            $warnings.Add($msg) | Out-Null
            return [ordered]@{
                Purged        = @()
                StashesPurged = @()
                ArchivedLogs  = @()
                Skipped       = $true
                Reason        = 'WarmSessionLive'
                Warnings      = @($warnings)
            }
        }
    }

    $gameNorm = Normalize-CpFullDir $GameDir
    $cetBase = Join-Path (Join-Path (Join-Path (Join-Path $gameNorm 'bin') 'x64') 'plugins') 'cyber_engine_tweaks'
    $modsDir = Join-Path $cetBase 'mods'

    if ([System.IO.Directory]::Exists($modsDir)) {
        $modsDirNorm = Normalize-CpFullDir $modsDir
        foreach ($d in @(Get-ChildItem -LiteralPath $modsDirNorm -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($d.Name -notmatch '^Edgerunners207[0-9A-Za-z_]*Dev$') { continue }
            $dNorm = Normalize-CpFullDir $d.FullName
            $dParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($dNorm))
            if (-not $dParent.Equals($modsDirNorm, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            if (Test-CpIsReparsePoint -Path $dNorm) {
                $w = "Skipping ReparsePoint dev CET dir: $dNorm"
                Write-Warning $w
                $warnings.Add($w) | Out-Null
                continue
            }
            if (-not [string]::IsNullOrWhiteSpace($ArchiveLogsToDir)) {
                try {
                    if (-not [System.IO.Directory]::Exists($ArchiveLogsToDir)) {
                        [System.IO.Directory]::CreateDirectory($ArchiveLogsToDir) | Out-Null
                    }
                    foreach ($lf in @(Get-ChildItem -LiteralPath $dNorm -Filter '*.log' -File -ErrorAction SilentlyContinue)) {
                        $dstLog = Join-Path $ArchiveLogsToDir $lf.Name
                        [System.IO.File]::Copy($lf.FullName, $dstLog, $true)
                        $archivedLogs.Add($dstLog) | Out-Null
                    }
                    $liveDbg = Join-Path $dNorm 'live_debug.txt'
                    if ([System.IO.File]::Exists($liveDbg)) {
                        $dstDbg = Join-Path $ArchiveLogsToDir ("{0}_live_debug.txt" -f $d.Name)
                        [System.IO.File]::Copy($liveDbg, $dstDbg, $true)
                        $archivedLogs.Add($dstDbg) | Out-Null
                    }
                } catch {
                    $w = "Failed to archive logs from '$dNorm': $($_.Exception.Message)"
                    Write-Warning $w
                    $warnings.Add($w) | Out-Null
                }
            }
            if (Remove-CpDirectoryWithRetry -Path $dNorm -MaxAttempts 6 -DelayMs 350) {
                $purged.Add($d.Name) | Out-Null
            } else {
                $w = "Failed to remove dev CET directory '$dNorm' after retries (cp_lock reconcile will backstop)."
                Write-Warning $w
                $warnings.Add($w) | Out-Null
            }
        }
    }

    if ([System.IO.Directory]::Exists($cetBase)) {
        $cetBaseNorm = Normalize-CpFullDir $cetBase
        foreach ($sd in @(Get-ChildItem -LiteralPath $cetBaseNorm -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($sd.Name -notmatch '^_cpdevkit_introskip_cetstash_') { continue }
            $sdNorm = Normalize-CpFullDir $sd.FullName
            $sdParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($sdNorm))
            if (-not $sdParent.Equals($cetBaseNorm, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            if (Test-CpIsReparsePoint -Path $sdNorm) { continue }
            if (Remove-CpDirectoryWithRetry -Path $sdNorm -MaxAttempts 5 -DelayMs 250) {
                $stashesPurged.Add($sd.Name) | Out-Null
            } else {
                $w = "Failed to remove stale CET stash directory '$sdNorm'."
                Write-Warning $w
                $warnings.Add($w) | Out-Null
            }
        }
    }

    return [ordered]@{
        Purged        = @($purged)
        StashesPurged = @($stashesPurged)
        ArchivedLogs  = @($archivedLogs)
        Skipped       = $false
        Reason        = 'OK'
        Warnings      = @($warnings)
    }
}

function Invoke-CpPruneTestResults {
    param(
        [Parameter(Mandatory = $true)][string]$ResultsRoot,
        [int]$KeepLatestRuns = 10,
        [string[]]$ProtectDirs = @(),
        [switch]$DryRun
    )
    $deleted = New-Object System.Collections.Generic.List[string]
    $kept = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    $reclaimed = [int64]0

    if ([string]::IsNullOrWhiteSpace($ResultsRoot) -or -not [System.IO.Directory]::Exists($ResultsRoot)) {
        return [ordered]@{
            Deleted        = @()
            Kept           = @()
            Skipped        = @()
            ReclaimedBytes = [int64]0
            DryRun         = [bool]$DryRun
        }
    }
    if (Test-CpIsReparsePoint -Path $ResultsRoot) {
        Write-Warning "Refusing to prune ReparsePoint ResultsRoot: $ResultsRoot"
        return [ordered]@{
            Deleted        = @()
            Kept           = @()
            Skipped        = @($ResultsRoot)
            ReclaimedBytes = [int64]0
            DryRun         = [bool]$DryRun
        }
    }

    $rootNorm = Normalize-CpFullDir $ResultsRoot
    if ($KeepLatestRuns -lt 0) { $KeepLatestRuns = 0 }

    $protectPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $protectNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($pd in @($ProtectDirs)) {
        if ([string]::IsNullOrWhiteSpace($pd)) { continue }
        try { $protectPaths.Add((Normalize-CpFullDir $pd)) | Out-Null } catch {}
        $leaf = [System.IO.Path]::GetFileName($pd.TrimEnd('\', '/'))
        if (-not [string]::IsNullOrWhiteSpace($leaf)) {
            $protectNames.Add($leaf) | Out-Null
        }
    }

    $runDirRegex = '^20\d{6}_\d{6}(?:_[A-Za-z0-9]+)*$'
    $candidates = New-Object System.Collections.Generic.List[object]
    foreach ($d in @(Get-ChildItem -LiteralPath $rootNorm -Directory -Force -ErrorAction SilentlyContinue)) {
        $dNorm = Normalize-CpFullDir $d.FullName
        $dParent = Normalize-CpFullDir ([System.IO.Path]::GetDirectoryName($dNorm))
        if (-not $dParent.Equals($rootNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
            $skipped.Add($d.Name) | Out-Null
            continue
        }
        if (Test-CpIsReparsePoint -Path $dNorm) {
            $skipped.Add($d.Name) | Out-Null
            continue
        }
        if ($d.Name -notmatch $runDirRegex) {
            $skipped.Add($d.Name) | Out-Null
            continue
        }
        $candidates.Add($d) | Out-Null
    }

    $sorted = @($candidates | Sort-Object -Property @(
        @{ Expression = { $_.CreationTimeUtc }; Descending = $true },
        @{ Expression = { $_.Name }; Descending = $true }
    ))

    $keptCount = 0
    foreach ($d in $sorted) {
        $dNorm = Normalize-CpFullDir $d.FullName
        $isProtected = $protectPaths.Contains($dNorm) -or $protectNames.Contains($d.Name)
        if ($isProtected) {
            $kept.Add($d.Name) | Out-Null
            continue
        }
        if ($keptCount -lt $KeepLatestRuns) {
            $keptCount++
            $kept.Add($d.Name) | Out-Null
            continue
        }
        if (Test-CpHasNestedReparsePoint -RootDir $dNorm) {
            Write-Warning "Skipping test_results dir containing nested ReparsePoint: $dNorm"
            $skipped.Add($d.Name) | Out-Null
            continue
        }
        $dirBytes = [int64]0
        try {
            foreach ($f in [System.IO.Directory]::GetFiles($dNorm, '*', [System.IO.SearchOption]::AllDirectories)) {
                try { $dirBytes += (New-Object System.IO.FileInfo($f)).Length } catch {}
            }
        } catch {}
        if ($DryRun) {
            $deleted.Add($d.Name) | Out-Null
            $reclaimed += $dirBytes
        } else {
            if (Remove-CpDirectoryWithRetry -Path $dNorm -MaxAttempts 4 -DelayMs 200) {
                $deleted.Add($d.Name) | Out-Null
                $reclaimed += $dirBytes
            } else {
                $skipped.Add($d.Name) | Out-Null
            }
        }
    }

    return [ordered]@{
        Deleted        = @($deleted)
        Kept           = @($kept)
        Skipped        = @($skipped)
        ReclaimedBytes = $reclaimed
        DryRun         = [bool]$DryRun
    }
}

# ---------------------------------------------------------------------------
# Upgrade #1: Single-Lease Warm GITL Session & FIFO File-IPC Helpers
# ---------------------------------------------------------------------------
function Test-CpWarmLeaseHeld {
    $heldRaw = [string]$env:CP_LOCK_HELD_RESOURCES
    $heldSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (-not [string]::IsNullOrWhiteSpace($heldRaw)) {
        foreach ($tok in ($heldRaw -split '[,;\s]+')) {
            $t = $tok.Trim()
            if (-not [string]::IsNullOrWhiteSpace($t)) { $heldSet.Add($t) | Out-Null }
        }
    }
    $required = @('game_runtime', 'desktop_ui', 'gpu_exclusive')
    $missing = @()
    foreach ($r in $required) {
        if (-not $heldSet.Contains($r)) { $missing += $r }
    }
    if ($missing.Count -gt 0) {
        throw ("-WarmServe must run inside an active cp_lock.ps1 gitl_live_test lease (missing CP_LOCK_HELD_RESOURCES: {0}). Wrap with: .\tools\cp_lock.ps1 run -LockProfile gitl_live_test -AcquireTimeoutSeconds 600 -MaxRunSeconds 900 -Command powershell.exe ..." -f ($missing -join ', '))
    }
    return $true
}

function Get-CpWorktreeModStat {
    param(
        [Parameter(Mandatory = $true)][string]$WorktreeRoot,
        [Parameter(Mandatory = $true)][string]$ModFolderName,
        [string]$ArchivePrefix = ''
    )
    if ([string]::IsNullOrWhiteSpace($ArchivePrefix)) { $ArchivePrefix = $ModFolderName }
    $wtNorm = Normalize-CpFullDir $WorktreeRoot
    $fileCount = 0
    $maxWriteTicks = [int64]0
    $totalBytes = [int64]0

    foreach ($subDir in @(
        (Join-Path (Join-Path (Join-Path $wtNorm 'r6') 'scripts') $ModFolderName),
        (Join-Path (Join-Path (Join-Path $wtNorm 'r6') 'tweaks') $ModFolderName)
    )) {
        if ([System.IO.Directory]::Exists($subDir)) {
            foreach ($f in @(Get-ChildItem -LiteralPath $subDir -Recurse -File -ErrorAction SilentlyContinue)) {
                $fileCount++
                $totalBytes += [int64]$f.Length
                $wt = [int64]$f.LastWriteTimeUtc.Ticks
                if ($wt -gt $maxWriteTicks) { $maxWriteTicks = $wt }
            }
        }
    }

    $archDir = Join-Path (Join-Path (Join-Path $wtNorm 'archive') 'pc') 'mod'
    if ([System.IO.Directory]::Exists($archDir)) {
        foreach ($pat in @(($ArchivePrefix + '*.archive'), ($ArchivePrefix + '*.xl'))) {
            foreach ($f in @(Get-ChildItem -LiteralPath $archDir -Filter $pat -File -ErrorAction SilentlyContinue)) {
                $fileCount++
                $totalBytes += [int64]$f.Length
                $wt = [int64]$f.LastWriteTimeUtc.Ticks
                if ($wt -gt $maxWriteTicks) { $maxWriteTicks = $wt }
            }
        }
    }

    return [ordered]@{
        fileCount        = $fileCount
        maxWriteUtcTicks = $maxWriteTicks
        totalBytes       = $totalBytes
    }
}

function Test-CpWorktreeModStatChanged {
    param(
        [object]$BootStat,
        [object]$CurrentStat
    )
    if ($null -eq $BootStat -or $null -eq $CurrentStat) { return $false }
    $bCount = [int](Get-CpJsonProp $BootStat 'fileCount' 0)
    $bTicks = [int64](Get-CpJsonProp $BootStat 'maxWriteUtcTicks' 0)
    $bBytes = [int64](Get-CpJsonProp $BootStat 'totalBytes' 0)
    $cCount = [int](Get-CpJsonProp $CurrentStat 'fileCount' 0)
    $cTicks = [int64](Get-CpJsonProp $CurrentStat 'maxWriteUtcTicks' 0)
    $cBytes = [int64](Get-CpJsonProp $CurrentStat 'totalBytes' 0)
    return ($bCount -ne $cCount) -or ($bTicks -ne $cTicks) -or ($bBytes -ne $cBytes)
}

function Write-CpWarmSessionRecord {
    param(
        [Parameter(Mandatory = $true)][hashtable]$SessionData,
        [string]$BrokerRoot = ''
    )
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    $payload = [ordered]@{ schemaVersion = 1 }
    foreach ($k in $SessionData.Keys) {
        if ($k -ne 'schemaVersion') {
            $payload[$k] = $SessionData[$k]
        }
    }
    Write-CpJsonAtomic -Path $bp.WarmSessionPath -Object $payload -Depth 8
}

function Remove-CpWarmSessionRecord {
    param([string]$BrokerRoot = '')
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    if ([System.IO.File]::Exists($bp.WarmSessionPath)) {
        Remove-CpFileWithRetry -Path $bp.WarmSessionPath
    }
}

function Clear-CpWarmIpcDir {
    param([string]$BrokerRoot = '')
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    if ([System.IO.Directory]::Exists($bp.WarmIpcDir)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $bp.WarmIpcDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            Remove-CpFileWithRetry -Path $f.FullName
        }
    }
}

function Read-CpNextWarmRequest {
    param([string]$BrokerRoot = '')
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    if (-not [System.IO.Directory]::Exists($bp.WarmIpcDir)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $bp.WarmIpcDir -Filter 'req_*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($f in $files) {
        if ($f.Name -like '*.tmp.*') { continue }
        $reqRes = Read-CpJsonShared -Path $f.FullName -MaxAttempts 4 -BaseDelayMs 20
        if ($reqRes.Status -eq 'Ok') {
            Remove-CpFileWithRetry -Path $f.FullName
            return $reqRes.Value
        }
        if ($reqRes.Status -ne 'Missing') {
            Remove-CpFileWithRetry -Path $f.FullName
        }
    }
    return $null
}

function Write-CpWarmResponse {
    param(
        [Parameter(Mandatory = $true)][string]$RequestId,
        [Parameter(Mandatory = $true)][object]$ResponseObj,
        [string]$BrokerRoot = ''
    )
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    if (-not [System.IO.Directory]::Exists($bp.WarmIpcDir)) {
        [System.IO.Directory]::CreateDirectory($bp.WarmIpcDir) | Out-Null
    }
    $resPath = Join-Path $bp.WarmIpcDir ("res_{0}.json" -f $RequestId)
    Write-CpJsonAtomic -Path $resPath -Object $ResponseObj -Depth 12
}

function Send-CpWarmRequest {
    param(
        [Parameter(Mandatory = $true)][string]$RepoName,
        [Parameter(Mandatory = $true)][ValidateSet('run', 'stop')][string]$Action,
        [hashtable]$Payload = @{},
        [string]$BrokerRoot = '',
        [int]$WaitTimeoutSec = 300
    )
    $bp = Resolve-CpBrokerPaths -BrokerRoot $BrokerRoot
    if ([System.IO.File]::Exists($bp.HumanPausePath)) {
        return [ordered]@{
            ExitCode = 20
            Error    = ("Blocked by HUMAN_PAUSE ({0})." -f $bp.HumanPausePath)
            Response = $null
        }
    }

    $st = Get-CpWarmSessionStatus -BrokerRoot $BrokerRoot -RepoName $RepoName
    if (-not $st.exists -or -not $st.isLive) {
        return [ordered]@{
            ExitCode = 1
            Error    = ("No live warm GITL session found at '{0}'. Start one with -WarmServe inside cp_lock.ps1 run -LockProfile gitl_live_test." -f $bp.WarmSessionPath)
            Response = $null
        }
    }
    if (-not $st.repoMatches) {
        $activeRepo = [string](Get-CpJsonProp $st.session 'repoName' '')
        return [ordered]@{
            ExitCode = 1
            Error    = ("Warm GITL session belongs to repo '{0}', not '{1}'. Stop it with -StopWarm first." -f $activeRepo, $RepoName)
            Response = $null
        }
    }
    if ($Action -eq 'run' -and -not $st.gameAlive) {
        return [ordered]@{
            ExitCode = 1
            Error    = 'Warm GITL session server is alive, but Cyberpunk2077 game process is not running.'
            Response = $null
        }
    }

    if (-not [System.IO.Directory]::Exists($bp.WarmIpcDir)) {
        [System.IO.Directory]::CreateDirectory($bp.WarmIpcDir) | Out-Null
    }

    # Capture warm session ownership metadata before issuing request (used for synchronous -Action 'stop' barrier)
    $capSrvPid       = [int](Get-CpJsonProp $st.session 'serverPid' 0)
    $capSrvTicks     = [int64](Get-CpJsonProp $st.session 'serverStartUtcTicks' 0)
    $capGamePid      = [int](Get-CpJsonProp $st.session 'gamePid' 0)
    $capGameTicks    = [int64](Get-CpJsonProp $st.session 'gameStartUtcTicks' 0)
    $capSessionId    = [string](Get-CpJsonProp $st.session 'sessionId' '')
    $capJournalRunId = [string](Get-CpJsonProp $st.session 'journalRunId' '')
    $capSavedGames   = [string](Get-CpJsonProp $st.session 'savedGamesDir' '')
    $capSavedNorm    = if (-not [string]::IsNullOrWhiteSpace($capSavedGames)) { Normalize-CpFullDir $capSavedGames } else { '' }

    $nowTicks = [int64][DateTime]::UtcNow.Ticks
    $guid8 = [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $reqId = ("{0:D20}_{1}_{2}" -f $nowTicks, $PID, $guid8)
    $reqPath = Join-Path $bp.WarmIpcDir ("req_{0}.json" -f $reqId)
    $resPath = Join-Path $bp.WarmIpcDir ("res_{0}.json" -f $reqId)

    $reqObj = [ordered]@{
        schemaVersion       = 1
        reqId               = $reqId
        action              = $Action
        repoName            = $RepoName
        clientPid           = $PID
        clientStartUtcTicks = (Get-CpProcessCreationTicks -TargetPid $PID)
        createdUtcTicks     = $nowTicks
        payload             = $Payload
    }
    Write-CpJsonAtomic -Path $reqPath -Object $reqObj -Depth 10

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $effWait = [Math]::Max(5, $WaitTimeoutSec)
    $stopAckResp = $null
    $stopAcked = $false
    while ($sw.Elapsed.TotalSeconds -lt $effWait) {
        if ([System.IO.File]::Exists($resPath)) {
            $resRead = Read-CpJsonShared -Path $resPath -MaxAttempts 6 -BaseDelayMs 25
            $resObj = if ($resRead.Status -eq 'Ok') { $resRead.Value } else { $null }
            Remove-CpFileWithRetry -Path $resPath
            if ($null -eq $resObj) {
                return [ordered]@{ ExitCode = 1; Error = 'Failed to parse warm IPC response JSON.'; Response = $null }
            }
            $rc = [int](Get-CpJsonProp $resObj 'exitCode' 0)
            $errMsg = [string](Get-CpJsonProp $resObj 'error' '')
            if ($Action -ne 'stop' -or $rc -ne 0) {
                return [ordered]@{ ExitCode = $rc; Error = $errMsg; Response = $resObj }
            }
            $stopAckResp = $resObj
            $stopAcked = $true
            break
        }
        if ([System.IO.File]::Exists($bp.HumanPausePath)) {
            Remove-CpFileWithRetry -Path $reqPath
            return [ordered]@{
                ExitCode = 20
                Error    = ("Blocked by HUMAN_PAUSE ({0}) while waiting for warm response." -f $bp.HumanPausePath)
                Response = $null
            }
        }
        $curSt = Get-CpWarmSessionStatus -BrokerRoot $BrokerRoot -RepoName $RepoName
        if (-not $curSt.isLive) {
            if ([System.IO.File]::Exists($resPath)) { continue }
            Remove-CpFileWithRetry -Path $reqPath
            if ($Action -eq 'stop') {
                $stopAckResp = [pscustomobject]@{ ok = $true; exitCode = 0; stopped = $true }
                $stopAcked = $true
                break
            }
            return [ordered]@{ ExitCode = 1; Error = 'Warm GITL server exited before completing request.'; Response = $null }
        }
        Start-Sleep -Milliseconds 150
    }

    if ($Action -eq 'stop' -and $stopAcked) {
        $bothDeadAtMs = [long]-1
        $srvAlive = $true
        $gameAlive = $true
        $sessOwned = $true
        $journalOwned = $false
        while ($sw.Elapsed.TotalSeconds -lt $effWait) {
            if ([System.IO.File]::Exists($bp.HumanPausePath)) {
                return [ordered]@{
                    ExitCode = 20
                    Error    = ("Blocked by HUMAN_PAUSE ({0}) while waiting for warm teardown." -f $bp.HumanPausePath)
                    Response = $stopAckResp
                }
            }

            $srvAlive = ($capSrvPid -gt 0) -and (Test-CpProcessAliveExact -TargetPid $capSrvPid -ExpectedCreationTicks $capSrvTicks)
            $gameAlive = ($capGamePid -gt 0) -and (Test-CpProcessAliveExact -TargetPid $capGamePid -ExpectedCreationTicks $capGameTicks)

            $sessOwned = $false
            $wsRead = Read-CpJsonShared -Path $bp.WarmSessionPath
            if ($wsRead.Status -eq 'Ok') {
                $wsCur = $wsRead.Value
                $wsPid = [int](Get-CpJsonProp $wsCur 'serverPid' 0)
                $wsSid = [string](Get-CpJsonProp $wsCur 'sessionId' '')
                if (($capSrvPid -gt 0 -and $wsPid -eq $capSrvPid) -or (-not [string]::IsNullOrWhiteSpace($capSessionId) -and $wsSid.Equals($capSessionId, [System.StringComparison]::OrdinalIgnoreCase))) {
                    $sessOwned = $true
                }
            } elseif ($wsRead.Status -ne 'Missing') {
                # Treat unreadable mid-delete/replace file as still present until next poll
                $sessOwned = $true
            }

            $journalOwned = $false
            $jRead = Read-CpJsonShared -Path $bp.ActiveJournalPath
            if ($jRead.Status -eq 'Ok') {
                $jCur = $jRead.Value
                $jRunId = [string](Get-CpJsonProp $jCur 'runId' '')
                $jSgRaw = [string](Get-CpJsonProp $jCur 'savedGamesDir' '')
                $jSgNorm = if (-not [string]::IsNullOrWhiteSpace($jSgRaw)) { Normalize-CpFullDir $jSgRaw } else { '' }
                $jStartTicks = [int64](Get-CpJsonProp $jCur 'runStartUtcTicks' 0)
                if ((-not [string]::IsNullOrWhiteSpace($capJournalRunId) -and $jRunId.Equals($capJournalRunId, [System.StringComparison]::OrdinalIgnoreCase)) -or
                    (-not [string]::IsNullOrWhiteSpace($capSessionId) -and $jRunId.Equals($capSessionId, [System.StringComparison]::OrdinalIgnoreCase)) -or
                    (-not [string]::IsNullOrWhiteSpace($capSavedNorm) -and -not [string]::IsNullOrWhiteSpace($jSgNorm) -and $jSgNorm.Equals($capSavedNorm, [System.StringComparison]::OrdinalIgnoreCase) -and $jStartTicks -gt 0 -and $jStartTicks -le $nowTicks)) {
                    $journalOwned = $true
                }
            } elseif ($jRead.Status -ne 'Missing') {
                # Treat unreadable mid-delete/replace journal as still present until next poll
                $journalOwned = $true
            }

            if (-not $srvAlive -and -not $gameAlive -and -not $sessOwned -and -not $journalOwned) {
                return [ordered]@{ ExitCode = 0; Error = ''; Response = $stopAckResp }
            }

            if (-not $srvAlive -and -not $gameAlive) {
                if ($bothDeadAtMs -lt 0) {
                    $bothDeadAtMs = $sw.ElapsedMilliseconds
                } elseif (($sw.ElapsedMilliseconds - $bothDeadAtMs) -ge 1500) {
                    if ($journalOwned) {
                        return [ordered]@{
                            ExitCode = 23
                            Error    = ("Warm teardown failed closed: server PID {0} and game PID {1} exited, but owned active_save_journal.json remains at '{2}'." -f $capSrvPid, $capGamePid, $bp.ActiveJournalPath)
                            Response = $stopAckResp
                        }
                    }
                    if ($sessOwned) {
                        return [ordered]@{
                            ExitCode = 1
                            Error    = ("Warm teardown failed closed: server PID {0} and game PID {1} exited, but owned warm_gitl_session.json remains at '{2}'." -f $capSrvPid, $capGamePid, $bp.WarmSessionPath)
                            Response = $stopAckResp
                        }
                    }
                }
            } else {
                $bothDeadAtMs = [long]-1
            }

            Start-Sleep -Milliseconds 150
        }
        return [ordered]@{
            ExitCode = 1
            Error    = ("Timed out after {0}s waiting for warm teardown (serverAlive={1}, gameAlive={2}, sessionOwned={3}, journalOwned={4})." -f $effWait, $srvAlive, $gameAlive, $sessOwned, $journalOwned)
            Response = $stopAckResp
        }
    }

    Remove-CpFileWithRetry -Path $reqPath
    return [ordered]@{
        ExitCode = 1
        Error    = ("Timed out after {0}s waiting for warm GITL response (reqId={1})." -f $effWait, $reqId)
        Response = $null
    }
}

function Invoke-CpSwapWarmSaveFixture {
    param(
        [Parameter(Mandatory = $true)][string]$JournalPath,
        [Parameter(Mandatory = $true)][string]$SavedGamesDir,
        [Parameter(Mandatory = $true)][string]$FixtureSourceDir,
        [Parameter(Mandatory = $true)][string]$CurrentSlotName,
        [int]$MinSlotNum = 900,
        [int]$MaxSlotNum = 999,
        [string[]]$CopyFilesOnly = @()
    )
    if (-not [System.IO.File]::Exists($JournalPath)) {
        throw "Cannot swap warm save fixture: active_save_journal.json missing at '$JournalPath'."
    }
    if (-not [System.IO.Directory]::Exists($FixtureSourceDir)) {
        throw "Cannot swap warm save fixture: source dir missing at '$FixtureSourceDir'."
    }
    $savedNorm = Normalize-CpFullDir $SavedGamesDir
    $oldSlotDir = Normalize-CpFullDir (Join-Path $savedNorm $CurrentSlotName)
    $jSwapRes = Read-CpJsonShared -Path $JournalPath
    if ($jSwapRes.Status -ne 'Ok') {
        throw "Cannot swap warm save fixture: failed to read journal '$JournalPath' ($($jSwapRes.Status)): $($jSwapRes.Error)"
    }
    $jObj = $jSwapRes.Value
    $schema = [int](Get-CpJsonProp $jObj 'schemaVersion' 0)
    if ($null -eq $jObj -or $schema -ne 1) {
        throw "Cannot swap warm save fixture: invalid journal schemaVersion ($schema)."
    }

    # Find a brand-new unused ManualSave-9yy slot (never overwrite CurrentSlotName in place)
    $newSlotName = ''
    $newSlotDir = ''
    for ($n = $MinSlotNum; $n -le $MaxSlotNum; $n++) {
        $candName = "ManualSave-$n"
        if ($candName.Equals($CurrentSlotName, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $candDir = Normalize-CpFullDir (Join-Path $savedNorm $candName)
        if (-not [System.IO.Directory]::Exists($candDir)) {
            $newSlotName = $candName
            $newSlotDir = $candDir
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($newSlotName)) {
        throw "No free ManualSave-${MinSlotNum}..${MaxSlotNum} slot available for warm fixture swap."
    }

    [System.IO.Directory]::CreateDirectory($newSlotDir) | Out-Null
    try {
        if ($CopyFilesOnly.Count -gt 0) {
            foreach ($fn in $CopyFilesOnly) {
                $srcF = Join-Path $FixtureSourceDir $fn
                if ([System.IO.File]::Exists($srcF)) {
                    [System.IO.File]::Copy($srcF, (Join-Path $newSlotDir $fn), $true)
                }
            }
        } else {
            Copy-Item -Path (Join-Path $FixtureSourceDir '*') -Destination $newSlotDir -Recurse -Force
        }
    } catch {
        $null = Remove-CpDirectoryWithRetry -Path $newSlotDir -MaxAttempts 3 -DelayMs 150
        throw
    }

    $preVol = @(Get-CpJsonProp $jObj 'preExistingVolatileSaves' @())
    $baseJournal = [ordered]@{
        schemaVersion            = 1
        runId                    = [string](Get-CpJsonProp $jObj 'runId' '')
        savedGamesDir            = [string](Get-CpJsonProp $jObj 'savedGamesDir' $savedNorm)
        stagedSlotName           = $newSlotName
        stagedSlotDir            = $newSlotDir
        stagedSlotDirs           = @($oldSlotDir, $newSlotDir)
        preExistingVolatileSaves = $preVol
        backupZipPath            = [string](Get-CpJsonProp $jObj 'backupZipPath' '')
        runStartUtcTicks         = [int64](Get-CpJsonProp $jObj 'runStartUtcTicks' 0)
        runMaxEndUtcTicks        = [int64](Get-CpJsonProp $jObj 'runMaxEndUtcTicks' 0)
    }
    # Step 1: atomically commit journal referencing both old and new slots (crash-safe window)
    Write-CpJsonAtomic -Path $JournalPath -Object $baseJournal -Depth 6

    # Step 2: remove old slot dir and narrow stagedSlotDirs to the new slot
    $oldRemoved = $true
    if ([System.IO.Directory]::Exists($oldSlotDir)) {
        $oldRemoved = Remove-CpDirectoryWithRetry -Path $oldSlotDir -MaxAttempts 5 -DelayMs 250
    }
    if ($oldRemoved) {
        $baseJournal['stagedSlotDirs'] = @($newSlotDir)
        Write-CpJsonAtomic -Path $JournalPath -Object $baseJournal -Depth 6
    }

    return [ordered]@{
        OldSlotName = $CurrentSlotName
        OldSlotDir  = $oldSlotDir
        NewSlotName = $newSlotName
        NewSlotDir  = $newSlotDir
        OldRemoved  = $oldRemoved
    }
}

function Add-CpWarmPrestagedFixtures {
    param(
        [Parameter(Mandatory = $true)][string]$JournalPath,
        [Parameter(Mandatory = $true)][string]$SavedGamesDir,
        [Parameter(Mandatory = $true)][string]$FixturesRoot,
        [Parameter(Mandatory = $true)][string]$PrimaryFixtureName,
        [Parameter(Mandatory = $true)][string]$PrimarySlotName,
        [int]$MinSlotNum = 900,
        [int]$MaxSlotNum = 999,
        [int]$MaxExtraFixtures = 9,
        [string[]]$CopyFilesOnly = @()
    )
    $fixtureMap = [ordered]@{}
    $fixtureMap[$PrimaryFixtureName] = $PrimarySlotName
    if ([string]::IsNullOrWhiteSpace($FixturesRoot) -or -not [System.IO.Directory]::Exists($FixturesRoot)) {
        return $fixtureMap
    }
    if (-not [System.IO.File]::Exists($JournalPath)) {
        return $fixtureMap
    }

    $savedNorm = Normalize-CpFullDir $SavedGamesDir
    $jPreRes = Read-CpJsonShared -Path $JournalPath
    if ($jPreRes.Status -ne 'Ok') { return $fixtureMap }
    $jObj = $jPreRes.Value
    $schema = [int](Get-CpJsonProp $jObj 'schemaVersion' 0)
    if ($null -eq $jObj -or $schema -ne 1) { return $fixtureMap }

    $stagedDirs = New-Object System.Collections.Generic.List[string]
    $seenDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $primarySlotDir = Normalize-CpFullDir (Join-Path $savedNorm $PrimarySlotName)
    if ($seenDirs.Add($primarySlotDir)) { $stagedDirs.Add($primarySlotDir) | Out-Null }
    foreach ($ex in @(Get-CpJsonProp $jObj 'stagedSlotDirs' @())) {
        $es = [string]$ex
        if (-not [string]::IsNullOrWhiteSpace($es)) {
            $en = Normalize-CpFullDir $es
            if ($seenDirs.Add($en)) { $stagedDirs.Add($en) | Out-Null }
        }
    }

    $planned = New-Object System.Collections.Generic.List[object]
    $extraCount = 0
    foreach ($fd in @(Get-ChildItem -LiteralPath $FixturesRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if ($extraCount -ge $MaxExtraFixtures) { break }
        if ($fd.Name.Equals($PrimaryFixtureName, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not [System.IO.File]::Exists((Join-Path $fd.FullName 'metadata.9.json'))) { continue }
        if (-not [System.IO.File]::Exists((Join-Path $fd.FullName 'sav.dat'))) { continue }

        $allocName = ''
        $allocDir = ''
        for ($n = $MinSlotNum; $n -le $MaxSlotNum; $n++) {
            $candName = "ManualSave-$n"
            $candDir = Normalize-CpFullDir (Join-Path $savedNorm $candName)
            if ((-not [System.IO.Directory]::Exists($candDir)) -and (-not $seenDirs.Contains($candDir))) {
                $allocName = $candName
                $allocDir = $candDir
                break
            }
        }
        if ([string]::IsNullOrWhiteSpace($allocName)) { break }
        $seenDirs.Add($allocDir) | Out-Null
        $stagedDirs.Add($allocDir) | Out-Null
        $planned.Add(@{ Name = $fd.Name; SrcDir = $fd.FullName; SlotName = $allocName; SlotDir = $allocDir }) | Out-Null
        $extraCount++
    }

    if ($planned.Count -eq 0) {
        return $fixtureMap
    }

    # Commit journal BEFORE copying sibling fixtures (crash-safe)
    $updatedJournal = [ordered]@{
        schemaVersion            = 1
        runId                    = [string](Get-CpJsonProp $jObj 'runId' '')
        savedGamesDir            = [string](Get-CpJsonProp $jObj 'savedGamesDir' $savedNorm)
        stagedSlotName           = [string](Get-CpJsonProp $jObj 'stagedSlotName' $PrimarySlotName)
        stagedSlotDir            = [string](Get-CpJsonProp $jObj 'stagedSlotDir' $primarySlotDir)
        stagedSlotDirs           = @($stagedDirs.ToArray())
        preExistingVolatileSaves = @(Get-CpJsonProp $jObj 'preExistingVolatileSaves' @())
        backupZipPath            = [string](Get-CpJsonProp $jObj 'backupZipPath' '')
        runStartUtcTicks         = [int64](Get-CpJsonProp $jObj 'runStartUtcTicks' 0)
        runMaxEndUtcTicks        = [int64](Get-CpJsonProp $jObj 'runMaxEndUtcTicks' 0)
    }
    Write-CpJsonAtomic -Path $JournalPath -Object $updatedJournal -Depth 6

    foreach ($plItem in $planned) {
        [System.IO.Directory]::CreateDirectory($plItem.SlotDir) | Out-Null
        if (@($CopyFilesOnly).Count -gt 0) {
            foreach ($fn in $CopyFilesOnly) {
                $srcF = Join-Path $plItem.SrcDir $fn
                if ([System.IO.File]::Exists($srcF)) {
                    [System.IO.File]::Copy($srcF, (Join-Path $plItem.SlotDir $fn), $true)
                }
            }
        } else {
            Copy-Item -Path (Join-Path $plItem.SrcDir '*') -Destination $plItem.SlotDir -Recurse -Force
        }
        $fixtureMap[$plItem.Name] = $plItem.SlotName
    }

    return $fixtureMap
}

Export-ModuleMember -Function @(
    'Resolve-CpBrokerPaths',
    'Remove-CpFileWithRetry',
    'Remove-CpDirectoryWithRetry',
    'Read-CpJsonShared',
    'Write-CpJsonAtomic',
    'Get-CpProcessCreationTicks',
    'Test-CpProcessAliveExact',
    'Write-CpManagedGameRecord',
    'Update-CpManagedGameHeartbeat',
    'Remove-CpManagedGameRecord',
    'Test-CpManagedGameOwnership',
    'Stop-CpManagedCyberpunkProcess',
    'Write-CpLastManagedExit',
    'Write-CpHumanActivityIfUnmanaged',
    'Test-CpProcessHangState',
    'Get-CpForegroundWindowInfo',
    'Test-CpForegroundUipiBlocked',
    'Invoke-CpForceForegroundWindow',
    'Send-CpSpacePulse',
    'Send-CpKeyPulse',
    'Capture-CpGameWindowPng',
    'Invoke-CpAutoSkipSpaceIfNeeded',
    'New-CpContactSheetPng',
    'Invoke-CpPruneSaveBackups',
    'Invoke-CpSaveJournalRecovery',
    'Get-CpWarmSessionStatus',
    'Sync-CpExclusiveCetHarness',
    'Remove-CpAllDevCetHarnesses',
    'Invoke-CpPruneTestResults',
    'Test-CpWarmLeaseHeld',
    'Get-CpWorktreeModStat',
    'Test-CpWorktreeModStatChanged',
    'Write-CpWarmSessionRecord',
    'Remove-CpWarmSessionRecord',
    'Clear-CpWarmIpcDir',
    'Read-CpNextWarmRequest',
    'Write-CpWarmResponse',
    'Send-CpWarmRequest',
    'Invoke-CpSwapWarmSaveFixture',
    'Add-CpWarmPrestagedFixtures'
)
