Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not ('CpGitlNativeV1' -as [type])) {
    $cpGitlNativeCs = @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class CpGitlNativeV1 {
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
    public static extern bool CloseHandle(IntPtr hObject);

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

    public static bool IsWindowResponsive(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return false;
        const uint WM_NULL = 0x0000;
        const uint SMTO_ABORTIFHUNG = 0x0002;
        UIntPtr res;
        return SendMessageTimeoutW(hWnd, WM_NULL, UIntPtr.Zero, IntPtr.Zero, SMTO_ABORTIFHUNG, 150u, out res) != IntPtr.Zero;
    }

    public static bool ForceForegroundWindow(IntPtr hWnd) {
        if (hWnd == IntPtr.Zero) return false;
        if (GetForegroundWindow() == hWnd) return true;
        if (!IsWindowResponsive(hWnd)) return false;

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

    public static bool SendKeyPulse(IntPtr hWnd, ushort vk, ushort scan, bool isExtended, bool tryActivate) {
        if (hWnd == IntPtr.Zero) return false;
        if (tryActivate) {
            ForceForegroundWindow(hWnd);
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

function Remove-CpDirectoryWithRetry {
    param(
        [string]$Path,
        [int]$MaxAttempts = 5,
        [int]$DelayMs = 400
    )
    if (-not [System.IO.Directory]::Exists($Path)) { return $true }
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        try {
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
            Start-Sleep -Milliseconds (120 * $attempt)
        }
    }
    throw ("Write-CpJsonAtomic failed for '{0}': {1}" -f $Path, $lastErr.Exception.Message)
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
    $rec = [ordered]@{
        pid                  = $GamePid
        start_time_utc_ticks = $StartFileTimeTicks
        start_time_utc       = $startUtcIso
        exe_path             = $ExePath
        run_id               = $RunId
    }
    Write-CpJsonAtomic -Path $RecordPath -Object $rec -Depth 5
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
    if ([string]::IsNullOrWhiteSpace($RecordPath) -or -not [System.IO.File]::Exists($RecordPath)) {
        return $false
    }
    try {
        $obj = Get-Content -LiteralPath $RecordPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $recPid = [int](Get-CpJsonProp $obj 'pid' -1)
        $recTicks = [int64](Get-CpJsonProp $obj 'start_time_utc_ticks' -1)
        return ($recPid -eq $TargetPid) -and ($recTicks -eq $TargetStartUtcTicks)
    } catch {
        return $false
    }
}

function Stop-CpManagedCyberpunkProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ExpectedPid,
        [Parameter(Mandatory = $true)][int64]$ExpectedFileTimeTicks,
        [Parameter(Mandatory = $true)][string]$RecordPath,
        [string]$Reason = 'managed cleanup'
    )
    $p = $null
    try {
        $p = Get-Process -Id $ExpectedPid -ErrorAction SilentlyContinue
    } catch {}
    if ($null -ne $p -and -not $p.HasExited) {
        $actualTicks = [int64]$p.StartTime.ToUniversalTime().ToFileTimeUtc()
        if ($ExpectedFileTimeTicks -gt 0 -and $actualTicks -ne $ExpectedFileTimeTicks) {
            throw "Refusing to stop PID ${ExpectedPid}: start_time_utc_ticks mismatch (expected $ExpectedFileTimeTicks, got $actualTicks)."
        }
        try { Stop-Process -Id $ExpectedPid -Force -ErrorAction SilentlyContinue } catch {}
        try { Wait-Process -Id $ExpectedPid -Timeout 15 -ErrorAction SilentlyContinue } catch {}
    }
    Remove-CpManagedGameRecord -RecordPath $RecordPath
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
    if ([System.IO.File]::Exists($RecordPath)) {
        try { $existing = Get-Content -LiteralPath $RecordPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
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
    $haPath = Join-Path $StateDir 'human_activity.json'
    $unmProc = $null
    foreach ($p in $running) {
        $pTicks = [int64]0
        try { $pTicks = [int64]$p.StartTime.ToUniversalTime().ToFileTimeUtc() } catch {}
        if (-not (Test-CpManagedGameOwnership -TargetPid ([int]$p.Id) -TargetStartUtcTicks $pTicks -RecordPath $mgPath)) {
            $unmProc = @{ Id = [int]$p.Id; Ticks = $pTicks }
            break
        }
    }
    if ($null -eq $unmProc) { return $false }

    $nowUtc = [DateTime]::UtcNow
    $nowTicks = [int64]$nowUtc.Ticks
    $cooldownTicks = [int64]([Math]::Max(0, $CooldownSeconds)) * 10000000L
    $prevUntil = [int64]0
    if ([System.IO.File]::Exists($haPath)) {
        try {
            $existingHa = Get-Content -LiteralPath $haPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $prevUntil = [int64](Get-CpJsonProp $existingHa 'cooldown_until_utc_ticks' 0)
        } catch {}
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

function Invoke-CpForceForegroundWindow {
    param([IntPtr]$Hwnd)
    if ($Hwnd -eq [IntPtr]::Zero) { return $false }
    $null = [CpGitlNativeV1]::SetProcessDPIAware()
    return [CpGitlNativeV1]::ForceForegroundWindow($Hwnd)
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
    if (-not [string]::IsNullOrWhiteSpace($JournalPath) -and [System.IO.File]::Exists($JournalPath)) {
        try {
            $jObj = Get-Content -LiteralPath $JournalPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -eq $jObj) { return 0 }
            $jZip = [string](Get-CpJsonProp $jObj 'backupZipPath' '')
            if (-not [string]::IsNullOrWhiteSpace($jZip)) {
                $protected.Add([System.IO.Path]::GetFullPath($jZip)) | Out-Null
            }
        } catch {
            # Fail-closed on corrupt/transient active_save_journal.json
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
    if ([System.IO.File]::Exists($haFile)) {
        try {
            $haObj = Get-Content -LiteralPath $haFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $lastUnm = [int64](Get-CpJsonProp $haObj 'last_seen_unmanaged_utc_ticks' 0)
            if ($lastUnm -ge $runStartTicks) {
                throw "HUMAN_SAVE_GUARD: human_activity.json recorded unmanaged session ($lastUnm >= runStartUtcTicks $runStartTicks). Refusing save-journal replay."
            }
        } catch {
            if ($_.Exception.Message -match 'HUMAN_SAVE_GUARD') { throw }
            throw "HUMAN_SAVE_GUARD: failed to parse human_activity.json (fail-closed): $($_.Exception.Message)"
        }
    }

    if ($WitnessedManagedCleanup) { return }

    $runMaxEndTicks = [int64](Get-CpJsonProp $JournalObj 'runMaxEndUtcTicks' 0)
    $jRunId = [string](Get-CpJsonProp $JournalObj 'runId' '')
    $matchedExitTicks = [int64]0
    $lmeFile = Join-Path $BrokerStateDir 'last_managed_exit.json'
    if (-not [string]::IsNullOrWhiteSpace($jRunId) -and [System.IO.File]::Exists($lmeFile)) {
        try {
            $lmeObj = Get-Content -LiteralPath $lmeFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $lmeRun = [string](Get-CpJsonProp $lmeObj 'run_id' '')
            $lmeEx  = [int64](Get-CpJsonProp $lmeObj 'exit_utc_ticks' 0)
            if ($lmeRun -eq $jRunId -and $lmeEx -gt 0) { $matchedExitTicks = $lmeEx }
        } catch {}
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

    $jObj = Get-Content -LiteralPath $JournalPath -Raw -Encoding UTF8 | ConvertFrom-Json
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
        if ([System.IO.Directory]::Exists($stagedDirNorm)) {
            $stagedRemoved = Remove-CpDirectoryWithRetry -Path $stagedDirNorm
        }

        if ($stagedRemoved) {
            Remove-CpFileWithRetry -Path $JournalPath
            $jRunId = [string](Get-CpJsonProp $jObj 'runId' '')
            try {
                Write-CpLastManagedExit -RecordPath (Join-Path $BrokerStateDir 'last_managed_exit.json') -RunId $jRunId -SavesSettledUtcTicks ([int64][DateTime]::UtcNow.Ticks)
            } catch {}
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

Export-ModuleMember -Function @(
    'Resolve-CpBrokerPaths',
    'Remove-CpFileWithRetry',
    'Write-CpJsonAtomic',
    'Write-CpManagedGameRecord',
    'Remove-CpManagedGameRecord',
    'Test-CpManagedGameOwnership',
    'Stop-CpManagedCyberpunkProcess',
    'Write-CpLastManagedExit',
    'Write-CpHumanActivityIfUnmanaged',
    'Test-CpProcessHangState',
    'Invoke-CpForceForegroundWindow',
    'Send-CpSpacePulse',
    'Send-CpKeyPulse',
    'Capture-CpGameWindowPng',
    'Invoke-CpPruneSaveBackups',
    'Invoke-CpSaveJournalRecovery'
)
