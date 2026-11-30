# Dev helper: screenshot the PCSX2 game window (title contains "pokered") to a PNG.
# Usage: capture_pcsx2.ps1 -Out out.png
param([string]$Out, [switch]$Fast)
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;using System.Text;using System.Collections.Generic;using System.Runtime.InteropServices;
public class WinCap4{
 public delegate bool EnumProc(IntPtr h,IntPtr l);
 [DllImport("user32.dll")]public static extern bool EnumWindows(EnumProc p,IntPtr l);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)]public static extern int GetWindowText(IntPtr h,StringBuilder s,int n);
 [DllImport("user32.dll")]public static extern bool IsWindowVisible(IntPtr h);
 [DllImport("user32.dll")]public static extern bool GetWindowRect(IntPtr h,out RC r);
 [DllImport("user32.dll")]public static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")]public static extern bool ShowWindow(IntPtr h,int cmd);
 [DllImport("user32.dll")]public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags);
 public struct RC{public int Left,Top,Right,Bottom;}
 public static IntPtr Find(string sub){IntPtr f=IntPtr.Zero;EnumWindows((h,l)=>{if(!IsWindowVisible(h))return true;var sb=new StringBuilder(256);GetWindowText(h,sb,256);if(sb.ToString().Contains(sub)){f=h;return false;}return true;},IntPtr.Zero);return f;}
}
"@
$hwnd=[WinCap4]::Find("pokered"); if($hwnd -eq [IntPtr]::Zero){throw "no pokered window"}
[WinCap4]::ShowWindow($hwnd,9)|Out-Null; Start-Sleep -Milliseconds 800
[WinCap4]::SetWindowPos($hwnd,[IntPtr](-1),0,0,0,0,0x0003)|Out-Null  # topmost (no move/resize) so other windows cannot cover the grab
if (-not $Fast) { [WinCap4]::SetForegroundWindow($hwnd)|Out-Null; Start-Sleep 1 }
$r=New-Object WinCap4+RC; [WinCap4]::GetWindowRect($hwnd,[ref]$r)|Out-Null
$w=$r.Right-$r.Left; $h=$r.Bottom-$r.Top
$bmp=New-Object Drawing.Bitmap $w,$h
$g=[Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($r.Left,$r.Top,0,0,$bmp.Size)
$bmp.Save($Out)
