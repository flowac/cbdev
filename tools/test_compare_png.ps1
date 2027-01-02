<#
.SYNOPSIS
    Modular, sandboxed offline unit & performance test suite for Compare-CpPng.ps1.

.DESCRIPTION
    Runs exclusively inside a disposable %TEMP%\cp_compare_png_test_<pid>_<guid8> sandbox
    cleaned deterministically in finally. Never modifies real repositories, <GameDir>,
    <SavedGames>, ~/.gemini, ~/.kimi-code, cb2079, or Pipe-master.

    Use -Filter '<wildcard>' to run a single atomic scenario in isolation on retry.
    Strictly 7-bit ASCII, zero BOM, Windows PowerShell 5.1 compatible.
#>

[CmdletBinding()]
param(
    [string]$Filter = '*'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing

$ToolsDir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$CompareScript = Join-Path $ToolsDir 'Compare-CpPng.ps1'

$SandboxName   = "cp_compare_png_test_{0}_{1}" -f $PID, ([Guid]::NewGuid().ToString('N').Substring(0, 8))
$SandboxRoot   = [System.IO.Path]::GetFullPath((Join-Path $env:TEMP $SandboxName)).TrimEnd('\', '/')
$SandboxPrefix = $SandboxRoot + '\'
[void][System.IO.Directory]::CreateDirectory($SandboxRoot)

$PassCount     = 0
$FailCount     = 0
$SkipCount     = 0

function Assert-InSandbox {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    if (-not $full.Equals($SandboxRoot, [StringComparison]::OrdinalIgnoreCase) -and
        -not $full.StartsWith($SandboxPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "SANDBOX GUARD VIOLATION: '$full' is outside '$SandboxRoot'."
    }
    return $full
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param([object]$Actual, [object]$Expected, [string]$Message)
    if ($Actual -ne $Expected) {
        throw "Assertion failed ($Message): expected='$Expected' actual='$Actual'"
    }
}

function Assert-Approx {
    param([double]$Actual, [double]$Expected, [double]$Tolerance, [string]$Message)
    if ([Math]::Abs($Actual - $Expected) -gt $Tolerance) {
        throw ("Assertion failed ({0}): expected={1} actual={2} tol={3}" -f $Message, $Expected, $Actual, $Tolerance)
    }
}

function New-SolidPng {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Width,
        [int]$Height,
        [int]$R,
        [int]$G,
        [int]$B,
        [int]$A = 255,
        [System.Drawing.Imaging.PixelFormat]$PixelFormat = [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
    )
    $full = Assert-InSandbox $Path
    $parent = Split-Path -Parent $full
    if (-not [string]::IsNullOrEmpty($parent) -and (-not [System.IO.Directory]::Exists($parent))) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }

    $bmp = $null
    $gfx = $null
    $ms = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($Width, $Height, $PixelFormat)
        $gfx = [System.Drawing.Graphics]::FromImage($bmp)
        $gfx.Clear([System.Drawing.Color]::FromArgb($A, $R, $G, $B))
        $gfx.Dispose()
        $gfx = $null
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        [System.IO.File]::WriteAllBytes($full, $ms.ToArray())
    } finally {
        if ($null -ne $gfx) { $gfx.Dispose() }
        if ($null -ne $ms) { $ms.Dispose() }
        if ($null -ne $bmp) { $bmp.Dispose() }
    }
    return $full
}

function New-PixelGridPng {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Width,
        [int]$Height,
        [scriptblock]$PixelSetter
    )
    $full = Assert-InSandbox $Path
    $parent = Split-Path -Parent $full
    if (-not [string]::IsNullOrEmpty($parent) -and (-not [System.IO.Directory]::Exists($parent))) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }

    $bmp = $null
    $ms = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        & $PixelSetter $bmp
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        [System.IO.File]::WriteAllBytes($full, $ms.ToArray())
    } finally {
        if ($null -ne $ms) { $ms.Dispose() }
        if ($null -ne $bmp) { $bmp.Dispose() }
    }
    return $full
}

function Read-PngPixelsUnlocked {
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $ms = $null
    $bmp = $null
    try {
        $ms = New-Object System.IO.MemoryStream(,$bytes)
        $bmp = New-Object System.Drawing.Bitmap($ms)
        $w = $bmp.Width
        $h = $bmp.Height
        $pixels = @{}
        for ($y = 0; $y -lt $h; $y++) {
            for ($x = 0; $x -lt $w; $x++) {
                $pixels["$x,$y"] = $bmp.GetPixel($x, $y)
            }
        }
        return [PSCustomObject]@{
            Width  = $w
            Height = $h
            Pixels = $pixels
        }
    } finally {
        if ($null -ne $bmp) { $bmp.Dispose() }
        if ($null -ne $ms) { $ms.Dispose() }
    }
}

function Format-ProcArg {
    param([string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    return ('"' + ($Arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"')
}

function Invoke-CompareCli {
    param([string[]]$Arguments)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.WorkingDirectory = $SandboxRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $fullArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CompareScript) + $Arguments
    $psi.Arguments = (($fullArgs | ForEach-Object { Format-ProcArg $_ }) -join ' ')

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $outText = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit()
        $errText = $errTask.GetAwaiter().GetResult()
        return [PSCustomObject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $outText
            StdErr   = $errText
            Combined = ($outText + "`n" + $errText).Trim()
        }
    } finally {
        $proc.Dispose()
    }
}

function Invoke-AtomicTest {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    if ($Name -notlike $Filter) {
        $script:SkipCount++
        return
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        & $Body
        $sw.Stop()
        $script:PassCount++
        Write-Host ("[PASS] {0} ({1} ms)" -f $Name, [int]$sw.ElapsedMilliseconds)
    } catch {
        $sw.Stop()
        $script:FailCount++
        Write-Host ("[FAIL] {0} ({1} ms): {2}" -f $Name, [int]$sw.ElapsedMilliseconds, $_.Exception.Message)
    }
}

try {
    # T01: Identical PNGs (same format and 24bpp vs 32bpp cross-format RGB equality)
    Invoke-AtomicTest 'T01_IdenticalPngs' {
        $a = New-SolidPng -Path (Join-Path $SandboxRoot 't01_a.png') -Width 32 -Height 16 -R 40 -G 120 -B 200
        $b = New-SolidPng -Path (Join-Path $SandboxRoot 't01_b.png') -Width 32 -Height 16 -R 40 -G 120 -B 200
        $c24 = New-SolidPng -Path (Join-Path $SandboxRoot 't01_c24.png') -Width 32 -Height 16 -R 40 -G 120 -B 200 -PixelFormat ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)

        $res = & $CompareScript -ReferencePath $a -CandidatePath $b
        Assert-Equal $res.IsIdentical $true 'identical same-format IsIdentical'
        Assert-Equal $res.IsBlack $false 'identical lit IsBlack'
        Assert-Approx $res.Mean 0.0 1e-9 'identical Mean'
        Assert-Approx $res.P99 0.0 1e-9 'identical P99'
        Assert-Equal $res.Max 0 'identical Max'
        Assert-Approx $res.LitPixelRatio 1.0 1e-9 'identical LitPixelRatio'
        Assert-Equal $res.ChangedPixelCount 0 'identical ChangedPixelCount'
        Assert-Equal $res.Width 32 'Width'
        Assert-Equal $res.Height 16 'Height'

        $res24 = & $CompareScript -ReferencePath $a -CandidatePath $c24
        Assert-Equal $res24.IsIdentical $true '24bpp vs 32bpp identical RGB'
        Assert-Equal $res24.Max 0 '24bpp vs 32bpp Max'
    }

    # T02: Pure black, sub-threshold unlit (RGB < 10), and threshold boundary (RGB == 10)
    Invoke-AtomicTest 'T02_BlackAndUnlitThresholds' {
        $litRef = New-SolidPng -Path (Join-Path $SandboxRoot 't02_lit.png') -Width 10 -Height 10 -R 80 -G 80 -B 80
        $black  = New-SolidPng -Path (Join-Path $SandboxRoot 't02_black.png') -Width 10 -Height 10 -R 0 -G 0 -B 0
        $unlit  = New-SolidPng -Path (Join-Path $SandboxRoot 't02_unlit9.png') -Width 10 -Height 10 -R 9 -G 9 -B 9
        $oneLit = New-PixelGridPng -Path (Join-Path $SandboxRoot 't02_one10.png') -Width 10 -Height 10 -PixelSetter {
            param($bmp)
            for ($y = 0; $y -lt 10; $y++) {
                for ($x = 0; $x -lt 10; $x++) {
                    $bmp.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 0, 0, 0))
                }
            }
            $bmp.SetPixel(5, 5, [System.Drawing.Color]::FromArgb(255, 10, 0, 0))
        }

        $rBlack = & $CompareScript -ReferencePath $litRef -CandidatePath $black
        Assert-Equal $rBlack.IsBlack $true 'pure black IsBlack'
        Assert-Approx $rBlack.LitPixelRatio 0.0 1e-9 'pure black LitPixelRatio'
        Assert-Equal $rBlack.LitPixelCount 0 'pure black LitPixelCount'
        Assert-Equal $rBlack.IsIdentical $false 'pure black vs lit IsIdentical'
        Assert-Approx $rBlack.Mean 80.0 1e-9 'pure black vs 80 Mean'
        Assert-Approx $rBlack.P99 80.0 1e-9 'pure black vs 80 P99'
        Assert-Equal $rBlack.Max 80 'pure black vs 80 Max'
        Assert-Equal $rBlack.ReferenceIsBlack $false 'lit ReferenceIsBlack'

        $rUnlit = & $CompareScript -ReferencePath $black -CandidatePath $unlit
        Assert-Equal $rUnlit.IsBlack $true 'RGB(9,9,9) IsBlack'
        Assert-Approx $rUnlit.LitPixelRatio 0.0 1e-9 'RGB(9,9,9) LitPixelRatio'
        Assert-Approx $rUnlit.Mean 9.0 1e-9 'RGB(9,9,9) Mean'
        Assert-Equal $rUnlit.Max 9 'RGB(9,9,9) Max'

        $rOne = & $CompareScript -ReferencePath $black -CandidatePath $oneLit
        Assert-Equal $rOne.IsBlack $false 'single RGB(10,0,0) pixel IsBlack=$false'
        Assert-Equal $rOne.LitPixelCount 1 'single lit pixel count'
        Assert-Approx $rOne.LitPixelRatio 0.01 1e-9 'single lit pixel ratio 1/100'
    }

    # T03: Analytically exact Mean, P99, Max, LitPixelRatio, and per-channel stats
    Invoke-AtomicTest 'T03_SyntheticKnownDeltaStats' {
        # 100 x 10 = 1000 pixels:
        #   970 pixels: ref(50,50,50) -> cand(50,50,50) [delta 0,0,0; mean 0]
        #    20 pixels: ref(50,50,50) -> cand(65,50,80) [delta 15,0,30; mean 15]
        #    10 pixels: ref(50,50,50) -> cand(100,100,100) [delta 50,50,50; mean 50]
        $ref = New-SolidPng -Path (Join-Path $SandboxRoot 't03_ref.png') -Width 100 -Height 10 -R 50 -G 50 -B 50
        $cand = New-PixelGridPng -Path (Join-Path $SandboxRoot 't03_cand.png') -Width 100 -Height 10 -PixelSetter {
            param($bmp)
            $baseCol = [System.Drawing.Color]::FromArgb(255, 50, 50, 50)
            $midCol  = [System.Drawing.Color]::FromArgb(255, 65, 50, 80)
            $hiCol   = [System.Drawing.Color]::FromArgb(255, 100, 100, 100)
            $i = 0
            for ($y = 0; $y -lt 10; $y++) {
                for ($x = 0; $x -lt 100; $x++) {
                    if ($i -lt 970) {
                        $bmp.SetPixel($x, $y, $baseCol)
                    } elseif ($i -lt 990) {
                        $bmp.SetPixel($x, $y, $midCol)
                    } else {
                        $bmp.SetPixel($x, $y, $hiCol)
                    }
                    $i++
                }
            }
        }

        $res = & $CompareScript -ReferencePath $ref -CandidatePath $cand
        Assert-Equal $res.IsIdentical $false 'known-delta IsIdentical'
        Assert-Equal $res.IsBlack $false 'known-delta IsBlack'
        Assert-Approx $res.LitPixelRatio 1.0 1e-9 'known-delta LitPixelRatio'
        Assert-Approx $res.Mean 0.8 1e-9 'known-delta Mean ((900+1500)/3000 = 0.8)'
        Assert-Approx $res.P99 15.0 1e-9 'known-delta P99 (rank 990 -> 15.0)'
        Assert-Equal $res.Max 50 'known-delta Max'
        Assert-Equal $res.ChangedPixelCount 30 'known-delta ChangedPixelCount'
        Assert-Approx $res.ChangedPixelRatio 0.03 1e-9 'known-delta ChangedPixelRatio'

        Assert-Approx $res.Channels.R.Mean 0.8 1e-9 'Channel R Mean'
        Assert-Approx $res.Channels.R.P99 15.0 1e-9 'Channel R P99'
        Assert-Equal $res.Channels.R.Max 50 'Channel R Max'

        Assert-Approx $res.Channels.G.Mean 0.5 1e-9 'Channel G Mean'
        Assert-Approx $res.Channels.G.P99 0.0 1e-9 'Channel G P99'
        Assert-Equal $res.Channels.G.Max 50 'Channel G Max'

        Assert-Approx $res.Channels.B.Mean 1.1 1e-9 'Channel B Mean'
        Assert-Approx $res.Channels.B.P99 30.0 1e-9 'Channel B P99'
        Assert-Equal $res.Channels.B.Max 50 'Channel B Max'

        # Partial lit ratio check: 25% lit, 75% black
        $partial = New-PixelGridPng -Path (Join-Path $SandboxRoot 't03_partial.png') -Width 100 -Height 10 -PixelSetter {
            param($bmp)
            $blk = [System.Drawing.Color]::FromArgb(255, 0, 0, 0)
            $lit = [System.Drawing.Color]::FromArgb(255, 0, 20, 0)
            $i = 0
            for ($y = 0; $y -lt 10; $y++) {
                for ($x = 0; $x -lt 100; $x++) {
                    if ($i -lt 250) { $bmp.SetPixel($x, $y, $lit) } else { $bmp.SetPixel($x, $y, $blk) }
                    $i++
                }
            }
        }
        $rPart = & $CompareScript -ReferencePath $ref -CandidatePath $partial
        Assert-Approx $rPart.LitPixelRatio 0.25 1e-9 'partial LitPixelRatio 0.25'
        Assert-Equal $rPart.IsBlack $false 'partial IsBlack=$false'
    }

    # T04: -DiffOutPath 16x amplification, 255 clamping, opaque alpha, and atomic overwrite
    Invoke-AtomicTest 'T04_DiffOutPathAmplificationAndClamp' {
        $ref = New-PixelGridPng -Path (Join-Path $SandboxRoot 't04_ref.png') -Width 4 -Height 2 -PixelSetter {
            param($bmp)
            for ($y = 0; $y -lt 2; $y++) {
                for ($x = 0; $x -lt 4; $x++) {
                    $bmp.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 100, 100, 100))
                }
            }
        }
        $cand = New-PixelGridPng -Path (Join-Path $SandboxRoot 't04_cand.png') -Width 4 -Height 2 -PixelSetter {
            param($bmp)
            for ($y = 0; $y -lt 2; $y++) {
                for ($x = 0; $x -lt 4; $x++) {
                    $bmp.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 100, 100, 100))
                }
            }
            # (0,0): delta (0, 0, 0) -> (0, 0, 0)
            # (1,0): delta (+1, +5, +10) -> (16, 80, 160)
            $bmp.SetPixel(1, 0, [System.Drawing.Color]::FromArgb(255, 101, 105, 110))
            # (2,0): delta (+15, +16, +155) -> (240, 255, 255)
            $bmp.SetPixel(2, 0, [System.Drawing.Color]::FromArgb(255, 115, 116, 255))
            # (3,0): negative delta (-4, -20, -100) -> abs (4, 20, 100) -> (64, 255, 255)
            $bmp.SetPixel(3, 0, [System.Drawing.Color]::FromArgb(255, 96, 80, 0))
        }

        $diffPath = Assert-InSandbox (Join-Path $SandboxRoot 'sub\t04_diff.png')
        $res = & $CompareScript -ReferencePath $ref -CandidatePath $cand -DiffOutPath $diffPath
        Assert-True ([System.IO.File]::Exists($diffPath)) 'DiffOutPath created in nested dir'
        Assert-Equal $res.DiffOutPath $diffPath 'DiffOutPath returned'

        $img = Read-PngPixelsUnlocked -Path $diffPath
        Assert-Equal $img.Width 4 'diff Width'
        Assert-Equal $img.Height 2 'diff Height'

        $p00 = $img.Pixels['0,0']
        Assert-Equal $p00.R 0 'p00 R'; Assert-Equal $p00.G 0 'p00 G'; Assert-Equal $p00.B 0 'p00 B'; Assert-Equal $p00.A 255 'p00 A'

        $p10 = $img.Pixels['1,0']
        Assert-Equal $p10.R 16 'p10 R (1*16)'; Assert-Equal $p10.G 80 'p10 G (5*16)'; Assert-Equal $p10.B 160 'p10 B (10*16)'; Assert-Equal $p10.A 255 'p10 A'

        $p20 = $img.Pixels['2,0']
        Assert-Equal $p20.R 240 'p20 R (15*16)'; Assert-Equal $p20.G 255 'p20 G (16*16 clamped)'; Assert-Equal $p20.B 255 'p20 B (155*16 clamped)'; Assert-Equal $p20.A 255 'p20 A'

        $p30 = $img.Pixels['3,0']
        Assert-Equal $p30.R 64 'p30 R (|-4|*16)'; Assert-Equal $p30.G 255 'p30 G (|-20|*16 clamped)'; Assert-Equal $p30.B 255 'p30 B (|-100|*16 clamped)'; Assert-Equal $p30.A 255 'p30 A'

        # Atomic overwrite of existing DiffOutPath
        $res2 = & $CompareScript -ReferencePath $ref -CandidatePath $ref -DiffOutPath $diffPath
        Assert-Equal $res2.IsIdentical $true 'overwrite identical'
        $img2 = Read-PngPixelsUnlocked -Path $diffPath
        Assert-Equal $img2.Pixels['1,0'].R 0 'overwritten diff is zeroed'
        Assert-Equal $img2.Pixels['1,0'].A 255 'overwritten diff alpha opaque'
    }

    # T05: Fail-closed on missing files, corrupt/truncated bytes, and dimension mismatch
    Invoke-AtomicTest 'T05_FailClosedErrors' {
        $valid16 = New-SolidPng -Path (Join-Path $SandboxRoot 't05_16x16.png') -Width 16 -Height 16 -R 20 -G 30 -B 40
        $valid24 = New-SolidPng -Path (Join-Path $SandboxRoot 't05_16x24.png') -Width 16 -Height 24 -R 20 -G 30 -B 40
        $garbage = Assert-InSandbox (Join-Path $SandboxRoot 't05_garbage.png')
        [System.IO.File]::WriteAllBytes($garbage, [System.Text.Encoding]::ASCII.GetBytes('NOT_A_REAL_PNG_FILE_AT_ALL_0123456789'))

        $trunc = Assert-InSandbox (Join-Path $SandboxRoot 't05_trunc.png')
        $goodBytes = [System.IO.File]::ReadAllBytes($valid16)
        $cutLen = [Math]::Max(34, $goodBytes.Length - 16)
        $truncBytes = New-Object byte[] $cutLen
        [Array]::Copy($goodBytes, 0, $truncBytes, 0, $cutLen)
        [System.IO.File]::WriteAllBytes($trunc, $truncBytes)

        $missing = Assert-InSandbox (Join-Path $SandboxRoot 't05_does_not_exist.png')
        $noDiff  = Assert-InSandbox (Join-Path $SandboxRoot 't05_must_not_exist_diff.png')

        # Dimension mismatch
        $threwDim = $false
        try {
            $null = & $CompareScript -ReferencePath $valid16 -CandidatePath $valid24 -DiffOutPath $noDiff
        } catch {
            $threwDim = ($_.Exception.Message -match 'dimension mismatch')
        }
        Assert-True $threwDim 'dimension mismatch throws'
        Assert-True (-not [System.IO.File]::Exists($noDiff)) 'dimension mismatch does not create DiffOutPath'

        # Missing reference
        $threwMissing = $false
        try {
            $null = & $CompareScript -ReferencePath $missing -CandidatePath $valid16 -DiffOutPath $noDiff
        } catch {
            $threwMissing = $true
        }
        Assert-True $threwMissing 'missing file throws'

        # Corrupt garbage bytes
        $threwGarbage = $false
        try {
            $null = & $CompareScript -ReferencePath $valid16 -CandidatePath $garbage -DiffOutPath $noDiff
        } catch {
            $threwGarbage = $true
        }
        Assert-True $threwGarbage 'corrupt garbage file throws'

        # Truncated PNG (valid signature + IHDR, missing IEND)
        $threwTrunc = $false
        try {
            $null = & $CompareScript -ReferencePath $valid16 -CandidatePath $trunc -DiffOutPath $noDiff
        } catch {
            $threwTrunc = $true
        }
        Assert-True $threwTrunc 'truncated PNG throws'
        Assert-True (-not [System.IO.File]::Exists($noDiff)) 'errors never create DiffOutPath'
    }

    # T06: Zero lingering file locks on both success and error paths
    Invoke-AtomicTest 'T06_ZeroLingeringFileLocks' {
        $pRef  = New-SolidPng -Path (Join-Path $SandboxRoot 't06_ref.png') -Width 16 -Height 16 -R 10 -G 20 -B 30
        $pCand = New-SolidPng -Path (Join-Path $SandboxRoot 't06_cand.png') -Width 16 -Height 16 -R 20 -G 30 -B 40
        $pDiff = Assert-InSandbox (Join-Path $SandboxRoot 't06_diff.png')

        $null = & $CompareScript -ReferencePath $pRef -CandidatePath $pCand -DiffOutPath $pDiff
        # Immediate delete with zero retries proves zero OS file locks
        [System.IO.File]::Delete($pRef)
        [System.IO.File]::Delete($pCand)
        [System.IO.File]::Delete($pDiff)
        Assert-True (-not [System.IO.File]::Exists($pRef)) 'pRef deleted immediately'
        Assert-True (-not [System.IO.File]::Exists($pCand)) 'pCand deleted immediately'
        Assert-True (-not [System.IO.File]::Exists($pDiff)) 'pDiff deleted immediately'

        # Error path lock check (dimension mismatch)
        $eA = New-SolidPng -Path (Join-Path $SandboxRoot 't06_ea.png') -Width 8 -Height 8 -R 5 -G 5 -B 5
        $eB = New-SolidPng -Path (Join-Path $SandboxRoot 't06_eb.png') -Width 12 -Height 8 -R 5 -G 5 -B 5
        $caught = $false
        try {
            $null = & $CompareScript -ReferencePath $eA -CandidatePath $eB
        } catch {
            $caught = $true
        }
        Assert-True $caught 'error path threw as expected'
        [System.IO.File]::WriteAllBytes($eA, [byte[]]@(1, 2, 3))
        [System.IO.File]::Delete($eA)
        [System.IO.File]::Delete($eB)
        Assert-True (-not [System.IO.File]::Exists($eA)) 'error path eA unlocked'
        Assert-True (-not [System.IO.File]::Exists($eB)) 'error path eB unlocked'
    }

    # T07: CLI -Json output & non-zero exit code on failure
    Invoke-AtomicTest 'T07_CliJsonAndExitCodes' {
        $a = New-SolidPng -Path (Join-Path $SandboxRoot 't07_a.png') -Width 8 -Height 8 -R 10 -G 20 -B 30
        $b = New-SolidPng -Path (Join-Path $SandboxRoot 't07_b.png') -Width 8 -Height 8 -R 20 -G 20 -B 30
        $d = Assert-InSandbox (Join-Path $SandboxRoot 't07_diff.png')

        $okProc = Invoke-CompareCli -Arguments @('-ReferencePath', $a, '-CandidatePath', $b, '-DiffOutPath', $d, '-Json')
        Assert-Equal $okProc.ExitCode 0 ("CLI -Json exit 0; stderr=" + $okProc.StdErr)
        $parsed = $okProc.StdOut | ConvertFrom-Json
        Assert-Equal $parsed.Width 8 'JSON Width'
        Assert-Equal $parsed.Height 8 'JSON Height'
        Assert-Equal $parsed.Max 10 'JSON Max'
        Assert-Approx ([double]$parsed.Mean) (10.0 / 3.0) 1e-6 'JSON Mean'
        Assert-Approx ([double]$parsed.P99) (10.0 / 3.0) 1e-6 'JSON P99'
        Assert-Equal $parsed.IsBlack $false 'JSON IsBlack'
        Assert-Equal $parsed.IsIdentical $false 'JSON IsIdentical'
        Assert-Approx ([double]$parsed.LitPixelRatio) 1.0 1e-9 'JSON LitPixelRatio'
        Assert-Equal $parsed.Channels.R.Max 10 'JSON Channels.R.Max'
        Assert-True ([System.IO.File]::Exists($d)) 'CLI DiffOutPath written'

        $badProc = Invoke-CompareCli -Arguments @('-ReferencePath', $a, '-CandidatePath', (Join-Path $SandboxRoot 'nope.png'), '-Json')
        Assert-True ($badProc.ExitCode -ne 0) 'CLI missing file exits non-zero'
    }

    # T08: 1920x1080 synthetic throughput (< 200 ms comparison budget)
    Invoke-AtomicTest 'T08_Throughput1080p' {
        $ref1080  = New-SolidPng -Path (Join-Path $SandboxRoot 't08_ref_1080p.png') -Width 1920 -Height 1080 -R 30 -G 60 -B 90
        $cand1080 = New-SolidPng -Path (Join-Path $SandboxRoot 't08_cand_1080p.png') -Width 1920 -Height 1080 -R 34 -G 60 -B 98
        $diff1080 = Assert-InSandbox (Join-Path $SandboxRoot 't08_diff_1080p.png')

        # Warm up Add-Type once on a 2x2 pair so -Filter 'T08_*' measures pure 1080p throughput
        $warmPng = New-SolidPng -Path (Join-Path $SandboxRoot 't08_warm.png') -Width 2 -Height 2 -R 0 -G 0 -B 0
        $null = & $CompareScript -ReferencePath $warmPng -CandidatePath $warmPng

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $res = & $CompareScript -ReferencePath $ref1080 -CandidatePath $cand1080
        $sw.Stop()

        Assert-Equal $res.Width 1920 '1080p Width'
        Assert-Equal $res.Height 1080 '1080p Height'
        Assert-Equal $res.PixelCount 2073600 '1080p PixelCount'
        Assert-Approx $res.Mean 4.0 1e-9 '1080p Mean ((4+0+8)/3 = 4.0)'
        Assert-Approx $res.P99 4.0 1e-9 '1080p P99'
        Assert-Equal $res.Max 8 '1080p Max'
        Assert-True ($res.ElapsedMs -lt 200.0) ("1080p compare ElapsedMs={0}ms exceeded 200ms budget" -f $res.ElapsedMs)
        Assert-True ($sw.Elapsed.TotalMilliseconds -lt 200.0) ("1080p total wall={0}ms exceeded 200ms budget" -f $sw.Elapsed.TotalMilliseconds)

        # Also validate 1080p with -DiffOutPath generation
        $resDiff = & $CompareScript -ReferencePath $ref1080 -CandidatePath $cand1080 -DiffOutPath $diff1080
        Assert-True ([System.IO.File]::Exists($diff1080)) '1080p diff PNG written'
        Assert-Equal $resDiff.Max 8 '1080p diff Max'
        Write-Host ("       1080p compare={0:N1} ms, with DiffOutPath={1:N1} ms" -f $res.ElapsedMs, $resDiff.ElapsedMs)
    }
} finally {
    if ([System.IO.Directory]::Exists($SandboxRoot)) {
        try {
            [System.IO.Directory]::Delete($SandboxRoot, $true)
        } catch {
            Write-Warning ("Failed to delete sandbox '{0}': {1}" -f $SandboxRoot, $_.Exception.Message)
        }
    }
}

Write-Host ""
Write-Host ("=== test_compare_png Summary: {0} passed, {1} failed, {2} skipped ===" -f $PassCount, $FailCount, $SkipCount)
if ($FailCount -gt 0) {
    exit 1
}
exit 0
