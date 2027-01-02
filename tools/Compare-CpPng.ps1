<#
.SYNOPSIS
    Optional, file-lock-free zero-LLM PNG RGB comparison and frame telemetry utility.

.DESCRIPTION
    Optional utility -- do not require in new plans or GITL harnesses (standard GITL QA
    uses Capture-CpGameWindowPng's built-in IsPngFileNearBlack, New-CpContactSheetPng
    contact sheets, and deterministic numeric/geometry checks, as live 3D TAA/lighting
    noise flips ~93-99% of pixels on full-frame A/B comparisons).

    Decodes a reference PNG and candidate PNG strictly from memory (ReadAllBytes ->
    MemoryStream -> System.Drawing.Bitmap -> LockBits Format32bppArgb) with deterministic
    finally disposal so neither inputs nor -DiffOutPath remain locked on disk.

    Computes RGB comparison metrics:
      - Mean          : arithmetic mean of absolute RGB channel deltas (0..255)
      - P99           : nearest-rank 99th percentile of per-pixel mean RGB delta (dR+dG+dB)/3
      - Max           : maximum single-channel absolute RGB delta (0..255)
      - LitPixelRatio : fraction of candidate pixels with any R/G/B >= LitThreshold (default 10)
      - IsBlack       : $true when LitPixelRatio <= BlackMaxLitRatio (default 0.0)
      - IsIdentical   : $true when Max == 0 (all RGB channels identical across all pixels)
      - Channels      : per-channel R, G, B summary ({ Mean, P99, Max })

    Optionally writes a Width x Height diff PNG to -DiffOutPath with per-channel
    min(255, |A - B| * Amplification) (default 16x) and opaque alpha (255), using atomic
    temp-file write + File.Replace/File.Move.

    Fails closed (throws / exits non-zero) on missing files, corrupt/truncated PNG bytes,
    or dimension mismatch.

    Strictly 7-bit ASCII, zero BOM, Windows PowerShell 5.1 compatible.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [Alias('RefPath', 'BaselinePath', 'PathA')]
    [string]$ReferencePath,

    [Parameter(Mandatory = $true, Position = 1)]
    [Alias('TargetPath', 'PathB')]
    [string]$CandidatePath,

    [string]$DiffOutPath = '',

    [ValidateRange(0, 255)]
    [int]$LitThreshold = 10,

    [ValidateRange(0.0, 1.0)]
    [double]$BlackMaxLitRatio = 0.0,

    [ValidateRange(1, 255)]
    [int]$Amplification = 16,

    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing

if (-not ('CpPngComparerV1' -as [type])) {
    $csharpSource = @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public sealed class CpPngChannelStatsV1
{
    public double Mean { get; set; }
    public double P99 { get; set; }
    public int Max { get; set; }
}

public sealed class CpPngCompareResultV1
{
    public string ReferencePath { get; set; }
    public string CandidatePath { get; set; }
    public int Width { get; set; }
    public int Height { get; set; }
    public long PixelCount { get; set; }
    public double Mean { get; set; }
    public double P99 { get; set; }
    public int Max { get; set; }
    public double LitPixelRatio { get; set; }
    public bool IsBlack { get; set; }
    public bool IsIdentical { get; set; }
    public long ChangedPixelCount { get; set; }
    public double ChangedPixelRatio { get; set; }
    public int LitThreshold { get; set; }
    public long LitPixelCount { get; set; }
    public double ReferenceLitPixelRatio { get; set; }
    public bool ReferenceIsBlack { get; set; }
    public CpPngChannelStatsV1 ChannelR { get; set; }
    public CpPngChannelStatsV1 ChannelG { get; set; }
    public CpPngChannelStatsV1 ChannelB { get; set; }
    public string DiffOutPath { get; set; }
    public int Amplification { get; set; }
    public double ElapsedMs { get; set; }
}

public static class CpPngComparerV1
{
    private static void ValidatePngFraming(byte[] rawBytes, string path)
    {
        if (rawBytes == null || rawBytes.Length < 33)
        {
            throw new InvalidDataException(string.Format("PNG file is empty or truncated: {0}", path));
        }

        if (rawBytes[0] != 0x89 || rawBytes[1] != 0x50 || rawBytes[2] != 0x4E || rawBytes[3] != 0x47 ||
            rawBytes[4] != 0x0D || rawBytes[5] != 0x0A || rawBytes[6] != 0x1A || rawBytes[7] != 0x0A)
        {
            throw new InvalidDataException(string.Format("File does not have a valid PNG signature: {0}", path));
        }

        long pos = 8;
        bool sawIhdr = false;
        bool sawIend = false;
        long totalLen = rawBytes.LongLength;

        while (pos < totalLen)
        {
            if (pos + 12 > totalLen)
            {
                throw new InvalidDataException(string.Format("Truncated PNG chunk header in: {0}", path));
            }

            long chunkLen =
                ((long)rawBytes[pos] << 24) |
                ((long)rawBytes[pos + 1] << 16) |
                ((long)rawBytes[pos + 2] << 8) |
                ((long)rawBytes[pos + 3]);

            if (chunkLen < 0 || pos + 12 + chunkLen > totalLen)
            {
                throw new InvalidDataException(string.Format("Truncated PNG chunk payload in: {0}", path));
            }

            byte t0 = rawBytes[pos + 4];
            byte t1 = rawBytes[pos + 5];
            byte t2 = rawBytes[pos + 6];
            byte t3 = rawBytes[pos + 7];

            if (!sawIhdr)
            {
                if (t0 != 0x49 || t1 != 0x48 || t2 != 0x44 || t3 != 0x52 || chunkLen != 13)
                {
                    throw new InvalidDataException(string.Format("Missing or invalid IHDR chunk in PNG: {0}", path));
                }
                sawIhdr = true;
            }

            pos += 12 + chunkLen;

            if (t0 == 0x49 && t1 == 0x45 && t2 == 0x4E && t3 == 0x44)
            {
                sawIend = true;
                break;
            }
        }

        if (!sawIhdr || !sawIend)
        {
            throw new InvalidDataException(string.Format("Incomplete PNG stream (missing IEND) in: {0}", path));
        }
    }

    private static byte[] DecodeBgraPixels(string path, out int width, out int height)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            throw new ArgumentException("PNG path cannot be empty.");
        }

        string fullPath = Path.GetFullPath(path);
        if (!File.Exists(fullPath))
        {
            throw new FileNotFoundException(string.Format("PNG file not found: {0}", fullPath), fullPath);
        }

        byte[] rawBytes = File.ReadAllBytes(fullPath);
        ValidatePngFraming(rawBytes, fullPath);

        MemoryStream ms = null;
        Bitmap bmp = null;
        BitmapData bd = null;
        try
        {
            ms = new MemoryStream(rawBytes, false);
            try
            {
                bmp = new Bitmap(ms);
            }
            catch (Exception ex)
            {
                throw new InvalidDataException(string.Format("Failed to decode PNG '{0}': {1}", fullPath, ex.Message), ex);
            }

            width = bmp.Width;
            height = bmp.Height;
            if (width <= 0 || height <= 0)
            {
                throw new InvalidDataException(string.Format("PNG '{0}' has invalid dimensions {1}x{2}.", fullPath, width, height));
            }

            Rectangle rect = new Rectangle(0, 0, width, height);
            try
            {
                bd = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            }
            catch (Exception ex)
            {
                throw new InvalidDataException(string.Format("Failed to lock PNG pixel buffer '{0}': {1}", fullPath, ex.Message), ex);
            }

            int rowBytes = width * 4;
            byte[] packed = new byte[rowBytes * height];
            int stride = bd.Stride;
            if (stride == rowBytes)
            {
                Marshal.Copy(bd.Scan0, packed, 0, packed.Length);
            }
            else
            {
                long baseAddr = bd.Scan0.ToInt64();
                for (int y = 0; y < height; y++)
                {
                    IntPtr rowPtr = new IntPtr(baseAddr + (long)y * (long)stride);
                    Marshal.Copy(rowPtr, packed, y * rowBytes, rowBytes);
                }
            }
            return packed;
        }
        finally
        {
            if (bd != null && bmp != null)
            {
                try { bmp.UnlockBits(bd); } catch { }
            }
            if (bmp != null)
            {
                bmp.Dispose();
            }
            if (ms != null)
            {
                ms.Dispose();
            }
        }
    }

    private static int FindPercentileBucket(long[] hist, long targetRank)
    {
        long cumulative = 0;
        for (int i = 0; i < hist.Length; i++)
        {
            cumulative += hist[i];
            if (cumulative >= targetRank)
            {
                return i;
            }
        }
        return hist.Length - 1;
    }

    private static void WriteDiffPngAtomic(string diffOutPath, int width, int height, byte[] diffBgra)
    {
        string fullPath = Path.GetFullPath(diffOutPath);
        string parentDir = Path.GetDirectoryName(fullPath);
        if (!string.IsNullOrEmpty(parentDir) && !Directory.Exists(parentDir))
        {
            Directory.CreateDirectory(parentDir);
        }

        byte[] pngBytes = null;
        Bitmap diffBmp = null;
        BitmapData bd = null;
        MemoryStream encMs = null;
        try
        {
            diffBmp = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            Rectangle rect = new Rectangle(0, 0, width, height);
            bd = diffBmp.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            int rowBytes = width * 4;
            int stride = bd.Stride;
            if (stride == rowBytes)
            {
                Marshal.Copy(diffBgra, 0, bd.Scan0, diffBgra.Length);
            }
            else
            {
                long baseAddr = bd.Scan0.ToInt64();
                for (int y = 0; y < height; y++)
                {
                    IntPtr rowPtr = new IntPtr(baseAddr + (long)y * (long)stride);
                    Marshal.Copy(diffBgra, y * rowBytes, rowPtr, rowBytes);
                }
            }
            diffBmp.UnlockBits(bd);
            bd = null;

            encMs = new MemoryStream();
            diffBmp.Save(encMs, ImageFormat.Png);
            pngBytes = encMs.ToArray();
        }
        finally
        {
            if (bd != null && diffBmp != null)
            {
                try { diffBmp.UnlockBits(bd); } catch { }
            }
            if (encMs != null)
            {
                encMs.Dispose();
            }
            if (diffBmp != null)
            {
                diffBmp.Dispose();
            }
        }

        string tmpPath = string.Format(
            "{0}.tmp.{1}.{2}",
            fullPath,
            Process.GetCurrentProcess().Id,
            Guid.NewGuid().ToString("N").Substring(0, 8)
        );
        try
        {
            File.WriteAllBytes(tmpPath, pngBytes);
            if (File.Exists(fullPath))
            {
                File.Replace(tmpPath, fullPath, null);
            }
            else
            {
                File.Move(tmpPath, fullPath);
            }
        }
        finally
        {
            if (File.Exists(tmpPath))
            {
                try { File.Delete(tmpPath); } catch { }
            }
        }
    }

    public static CpPngCompareResultV1 Compare(
        string referencePath,
        string candidatePath,
        string diffOutPath,
        int litThreshold,
        double blackMaxLitRatio,
        int amplification)
    {
        Stopwatch sw = Stopwatch.StartNew();

        int refW;
        int refH;
        int candW;
        int candH;

        byte[] refPixels = DecodeBgraPixels(referencePath, out refW, out refH);
        byte[] candPixels = DecodeBgraPixels(candidatePath, out candW, out candH);

        if (refW != candW || refH != candH)
        {
            throw new InvalidOperationException(
                string.Format(
                    "PNG dimension mismatch: reference is {0}x{1}, candidate is {2}x{3}.",
                    refW, refH, candW, candH
                )
            );
        }

        long pixelCount = (long)refW * (long)refH;
        int totalBytes = refPixels.Length;

        bool writeDiff = !string.IsNullOrWhiteSpace(diffOutPath);
        byte[] diffPixels = writeDiff ? new byte[totalBytes] : null;

        long[] pixelSumHist = new long[766];
        long[] histR = new long[256];
        long[] histG = new long[256];
        long[] histB = new long[256];

        long sumR = 0;
        long sumG = 0;
        long sumB = 0;
        int maxR = 0;
        int maxG = 0;
        int maxB = 0;
        long changedPixels = 0;
        long candLitPixels = 0;
        long refLitPixels = 0;

        for (int idx = 0; idx < totalBytes; idx += 4)
        {
            int bA = refPixels[idx];
            int gA = refPixels[idx + 1];
            int rA = refPixels[idx + 2];

            int bB = candPixels[idx];
            int gB = candPixels[idx + 1];
            int rB = candPixels[idx + 2];

            if (rA >= litThreshold || gA >= litThreshold || bA >= litThreshold)
            {
                refLitPixels++;
            }
            if (rB >= litThreshold || gB >= litThreshold || bB >= litThreshold)
            {
                candLitPixels++;
            }

            int dB = bA >= bB ? (bA - bB) : (bB - bA);
            int dG = gA >= gB ? (gA - gB) : (gB - gA);
            int dR = rA >= rB ? (rA - rB) : (rB - rA);

            sumB += dB;
            sumG += dG;
            sumR += dR;

            if (dB > maxB) { maxB = dB; }
            if (dG > maxG) { maxG = dG; }
            if (dR > maxR) { maxR = dR; }

            histB[dB]++;
            histG[dG]++;
            histR[dR]++;

            int pixelSum = dR + dG + dB;
            pixelSumHist[pixelSum]++;
            if (pixelSum > 0)
            {
                changedPixels++;
            }

            if (writeDiff)
            {
                int ampB = dB * amplification;
                int ampG = dG * amplification;
                int ampR = dR * amplification;
                diffPixels[idx] = (byte)(ampB > 255 ? 255 : ampB);
                diffPixels[idx + 1] = (byte)(ampG > 255 ? 255 : ampG);
                diffPixels[idx + 2] = (byte)(ampR > 255 ? 255 : ampR);
                diffPixels[idx + 3] = 255;
            }
        }

        string resolvedDiffOut = "";
        if (writeDiff)
        {
            resolvedDiffOut = Path.GetFullPath(diffOutPath);
            WriteDiffPngAtomic(resolvedDiffOut, refW, refH, diffPixels);
        }

        long targetRank = (long)Math.Ceiling(0.99 * (double)pixelCount);
        if (targetRank < 1) { targetRank = 1; }
        if (targetRank > pixelCount) { targetRank = pixelCount; }

        int maxChannel = maxR;
        if (maxG > maxChannel) { maxChannel = maxG; }
        if (maxB > maxChannel) { maxChannel = maxB; }

        double meanRgb = (double)(sumR + sumG + sumB) / (3.0 * (double)pixelCount);
        double p99Rgb = (double)FindPercentileBucket(pixelSumHist, targetRank) / 3.0;
        double litRatio = (double)candLitPixels / (double)pixelCount;
        double refLitRatio = (double)refLitPixels / (double)pixelCount;

        CpPngChannelStatsV1 chR = new CpPngChannelStatsV1
        {
            Mean = (double)sumR / (double)pixelCount,
            P99 = (double)FindPercentileBucket(histR, targetRank),
            Max = maxR
        };
        CpPngChannelStatsV1 chG = new CpPngChannelStatsV1
        {
            Mean = (double)sumG / (double)pixelCount,
            P99 = (double)FindPercentileBucket(histG, targetRank),
            Max = maxG
        };
        CpPngChannelStatsV1 chB = new CpPngChannelStatsV1
        {
            Mean = (double)sumB / (double)pixelCount,
            P99 = (double)FindPercentileBucket(histB, targetRank),
            Max = maxB
        };

        sw.Stop();

        return new CpPngCompareResultV1
        {
            ReferencePath = Path.GetFullPath(referencePath),
            CandidatePath = Path.GetFullPath(candidatePath),
            Width = refW,
            Height = refH,
            PixelCount = pixelCount,
            Mean = meanRgb,
            P99 = p99Rgb,
            Max = maxChannel,
            LitPixelRatio = litRatio,
            IsBlack = (litRatio <= blackMaxLitRatio),
            IsIdentical = (maxChannel == 0),
            ChangedPixelCount = changedPixels,
            ChangedPixelRatio = (double)changedPixels / (double)pixelCount,
            LitThreshold = litThreshold,
            LitPixelCount = candLitPixels,
            ReferenceLitPixelRatio = refLitRatio,
            ReferenceIsBlack = (refLitRatio <= blackMaxLitRatio),
            ChannelR = chR,
            ChannelG = chG,
            ChannelB = chB,
            DiffOutPath = resolvedDiffOut,
            Amplification = amplification,
            ElapsedMs = sw.Elapsed.TotalMilliseconds
        };
    }
}
'@
    Add-Type -TypeDefinition $csharpSource -ReferencedAssemblies @('System.Drawing')
}

$raw = [CpPngComparerV1]::Compare(
    $ReferencePath,
    $CandidatePath,
    $DiffOutPath,
    $LitThreshold,
    $BlackMaxLitRatio,
    $Amplification
)

$result = [PSCustomObject]@{
    ReferencePath          = $raw.ReferencePath
    CandidatePath          = $raw.CandidatePath
    Width                  = $raw.Width
    Height                 = $raw.Height
    PixelCount             = $raw.PixelCount
    Mean                   = $raw.Mean
    P99                    = $raw.P99
    Max                    = $raw.Max
    LitPixelRatio          = $raw.LitPixelRatio
    IsBlack                = $raw.IsBlack
    IsIdentical            = $raw.IsIdentical
    ChangedPixelCount      = $raw.ChangedPixelCount
    ChangedPixelRatio      = $raw.ChangedPixelRatio
    LitThreshold           = $raw.LitThreshold
    LitPixelCount          = $raw.LitPixelCount
    ReferenceLitPixelRatio = $raw.ReferenceLitPixelRatio
    ReferenceIsBlack       = $raw.ReferenceIsBlack
    Channels               = [PSCustomObject]@{
        R = [PSCustomObject]@{ Mean = $raw.ChannelR.Mean; P99 = $raw.ChannelR.P99; Max = $raw.ChannelR.Max }
        G = [PSCustomObject]@{ Mean = $raw.ChannelG.Mean; P99 = $raw.ChannelG.P99; Max = $raw.ChannelG.Max }
        B = [PSCustomObject]@{ Mean = $raw.ChannelB.Mean; P99 = $raw.ChannelB.P99; Max = $raw.ChannelB.Max }
    }
    DiffOutPath            = $raw.DiffOutPath
    Amplification          = $raw.Amplification
    ElapsedMs              = [Math]::Round($raw.ElapsedMs, 3)
}

if ($Json) {
    $result | ConvertTo-Json -Depth 5
} else {
    $result
}
