# Captures the Vivado main window into a PNG (used by scripts/wave_screenshots.tcl).
param(
    [Parameter(Mandatory = $true)][string]$OutFile,
    [int]$DelaySeconds = 4
)

Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class VivadoWindow {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
    [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int command);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    public static IntPtr Find(string fragment) {
        IntPtr found = IntPtr.Zero;
        int bestArea = 0;
        EnumWindows(delegate (IntPtr hWnd, IntPtr lParam) {
            if (!IsWindowVisible(hWnd)) { return true; }
            StringBuilder title = new StringBuilder(512);
            GetWindowText(hWnd, title, 512);
            if (title.ToString().Contains(fragment)) {
                RECT r;
                GetWindowRect(hWnd, out r);
                int area = (r.Right - r.Left) * (r.Bottom - r.Top);
                if (area > bestArea) { bestArea = area; found = hWnd; }
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@

[VivadoWindow]::SetProcessDPIAware() | Out-Null
$window = [VivadoWindow]::Find('Vivado 2023.1')
if ($window -eq [IntPtr]::Zero) {
    Write-Output 'CAPTURE_FAILED no Vivado window'
    exit 1
}
[VivadoWindow]::ShowWindow($window, 3) | Out-Null      # maximise
Start-Sleep -Seconds $DelaySeconds

$rect = New-Object VivadoWindow+RECT
[VivadoWindow]::GetWindowRect($window, [ref]$rect) | Out-Null
$width  = $rect.Right - $rect.Left
$height = $rect.Bottom - $rect.Top
$bitmap   = New-Object System.Drawing.Bitmap $width, $height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$hdc      = $graphics.GetHdc()
$ok       = [VivadoWindow]::PrintWindow($window, $hdc, 2)   # PW_RENDERFULLCONTENT
$graphics.ReleaseHdc($hdc)
$bitmap.Save($OutFile, [System.Drawing.Imaging.ImageFormat]::Png)
$graphics.Dispose()
$bitmap.Dispose()
Write-Output "CAPTURED $OutFile ${width}x${height} printwindow=$ok"
