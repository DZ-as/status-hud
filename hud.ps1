param(
  [Parameter(Mandatory = $true)][string]$StatusPath,
  [string]$Anchor = 'top-center',
  [string]$OpenUrl = '',
  [string]$HideUrl = ''
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace HudStatus {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

  [StructLayout(LayoutKind.Sequential)]
  public struct MONITORINFO {
    public int cbSize;
    public RECT rcMonitor;
    public RECT rcWork;
    public uint dwFlags;
  }

  public static class Native {
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hAfter, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
    [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFO mi);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

    // 0 = normal, 1 = a fullscreen application is in front, 2 = fullscreen but DSH itself.
    public static int CheckFullscreen()
    {
      IntPtr fg = GetForegroundWindow();
      if (fg == IntPtr.Zero) return 0;

      IntPtr mon = MonitorFromWindow(fg, 2);
      MONITORINFO mi = new MONITORINFO();
      mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
      if (!GetMonitorInfo(mon, ref mi)) return 0;

      RECT r;
      if (!GetWindowRect(fg, out r)) return 0;
      if (r.Left > mi.rcMonitor.Left || r.Top > mi.rcMonitor.Top) return 0;
      if (r.Right < mi.rcMonitor.Right || r.Bottom < mi.rcMonitor.Bottom) return 0;

      uint pid;
      GetWindowThreadProcessId(fg, out pid);
      string name = "";
      try { name = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch { }
      if (name.IndexOf("Harness", StringComparison.OrdinalIgnoreCase) >= 0) return 2;
      return 1;
    }
  }
}
'@

$statusDir = [System.IO.Path]::GetDirectoryName($StatusPath)
$logPath = Join-Path $statusDir 'hud.log'
$script:SignalPath = Join-Path $statusDir 'event.signal'

function Write-HudLog([string]$Message) {
  try { Add-Content -LiteralPath $logPath -Value ((Get-Date).ToString('s') + ' ' + $Message) -Encoding UTF8 } catch {}
}

function Read-Shared([string]$path) {
  # Share ReadWrite+Delete so a read never blocks the writer's atomic rename.
  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  $stream = New-Object System.IO.FileStream $path, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::Read), $share
  try {
    $reader = New-Object System.IO.StreamReader $stream, ([System.Text.Encoding]::UTF8)
    return $reader.ReadToEnd()
  } finally {
    $stream.Dispose()
  }
}

function Read-Status {
  if (-not (Test-Path -LiteralPath $StatusPath)) { return $null }
  try {
    $raw = Read-Shared $StatusPath
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
  } catch {
    return $null
  }
}

function Format-Elapsed([double]$seconds) {
  if ($seconds -lt 0) { $seconds = 0 }
  $total = [int][math]::Floor($seconds)
  $h = [int][math]::Floor($total / 3600)
  $m = [int][math]::Floor(($total % 3600) / 60)
  $s = $total % 60
  if ($h -gt 0) { return ('{0}:{1:00}:{2:00}' -f $h, $m, $s) }
  return ('{0}:{1:00}' -f $m, $s)
}

function StateColor([string]$state) {
  switch ($state) {
    'running' { return '#4C8DFF' }
    'waiting' { return '#F5A524' }
    'done' { return '#22C55E' }
    'error' { return '#EF4444' }
    default { return '#64748B' }
  }
}

function Brush([string]$hex) {
  return (New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($hex)))
}

# ------------------------------------------------------------------ window
$CARD_W = 360.0
$CARD_H = 88.0
$GAP_TOP = 6.0
$HIDDEN_TOP = -12000.0

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="DSH Status"
        WindowStyle="None"
        AllowsTransparency="True"
        Background="Transparent"
        ShowInTaskbar="False"
        Topmost="True"
        ResizeMode="NoResize"
        ShowActivated="False"
        SizeToContent="Height"
        Width="360">
  <Border x:Name="Card"
          CornerRadius="12"
          Background="#F2131720"
          BorderBrush="#2AE5ECF7"
          BorderThickness="1"
          Cursor="Hand">
    <Border.RenderTransform>
      <TranslateTransform x:Name="CardShift" Y="0" />
    </Border.RenderTransform>
    <Border.Effect>
      <DropShadowEffect BlurRadius="18" ShadowDepth="0" Opacity="0.55" Color="#000000" />
    </Border.Effect>
    <Grid Margin="16,12,16,12">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto" />
        <RowDefinition Height="Auto" />
        <RowDefinition Height="Auto" />
      </Grid.RowDefinitions>
      <StackPanel Grid.Row="0" Orientation="Horizontal">
        <Ellipse x:Name="Dot" Width="8" Height="8" VerticalAlignment="Center" />
        <TextBlock x:Name="Title" Margin="9,0,0,0" FontSize="13" FontWeight="SemiBold"
                   Foreground="#E9EEF7" TextTrimming="CharacterEllipsis" MaxWidth="310" />
      </StackPanel>
      <TextBlock x:Name="StateLine" Grid.Row="1" Margin="17,7,0,0" FontSize="12" />
      <TextBlock x:Name="Detail" Grid.Row="2" Margin="17,5,0,0" FontSize="10.5"
                 Foreground="#8B95A6" TextTrimming="CharacterEllipsis" MaxWidth="310" />
    </Grid>
  </Border>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)
$script:Card = $script:Window.FindName('Card')
$script:CardShift = $script:Window.FindName('CardShift')
$script:Dot = $script:Window.FindName('Dot')
$script:Title = $script:Window.FindName('Title')
$script:StateLine = $script:Window.FindName('StateLine')
$script:Detail = $script:Window.FindName('Detail')

$script:Shown = $false
$script:ShownAt = [DateTime]::MinValue
$script:ShownKind = ''
$script:ShownSid = ''
$script:LastEventAt = 0
$script:PopupEnabled = $true
$script:PopupMs = 2500
$script:GameMode = $false
$script:Tick = 0
$script:SignalSeen = ''
$script:Snapshot = $null

function Get-CardHeight {
  $h = 0.0
  try { $h = [double]$script:Window.ActualHeight } catch { $h = 0 }
  if ($h -lt 20) { $h = $CARD_H }
  return $h
}

function Apply-Position {
  $wa = [System.Windows.SystemParameters]::WorkArea
  $script:Window.Width = $CARD_W
  # height comes from SizeToContent; only the width is driven here
  switch ($Anchor) {
    'top-left' { $script:Window.Left = $wa.Left + 12; $script:Window.Top = $wa.Top + $GAP_TOP }
    'top-right' { $script:Window.Left = $wa.Right - $CARD_W - 12; $script:Window.Top = $wa.Top + $GAP_TOP }
    'bottom-left' { $script:Window.Left = $wa.Left + 12; $script:Window.Top = $wa.Bottom - (Get-CardHeight) - 12 }
    'bottom-right' { $script:Window.Left = $wa.Right - $CARD_W - 12; $script:Window.Top = $wa.Bottom - (Get-CardHeight) - 12 }
    default {
      $script:Window.Left = $wa.Left + [math]::Round(($wa.Width - $CARD_W) / 2)
      $script:Window.Top = $wa.Top + $GAP_TOP
    }
  }
}

function Hide-Popup {
  if (-not $script:Shown) { return }
  $script:Shown = $false
  $script:Window.Top = $HIDDEN_TOP
}

function Show-Popup($snapshot, $event) {
  $session = $null
  $sid = [string]$event.sid
  if ($sid) {
    foreach ($item in @($snapshot.sessions)) {
      if ([string]$item.id -eq $sid) { $session = $item; break }
    }
  }
  if ($null -eq $session) {
    $list = @($snapshot.sessions)
    if ($list.Count -gt 0) { $session = $list[0] }
  }
  if ($null -eq $session) { return }

  $state = [string]$session.state
  $color = StateColor $state
  $script:Dot.Fill = Brush $color
  $script:StateLine.Foreground = Brush $color
  $script:Card.BorderBrush = Brush $color

  $script:Title.Text = [string]$session.title
  if ([string]::IsNullOrWhiteSpace($script:Title.Text)) { $script:Title.Text = [string]$session.workspace }

  $stateText = [string]$session.stateText
  if ([string]::IsNullOrWhiteSpace($stateText)) { $stateText = $state }
  $elapsed = ''
  if ($null -ne $session.elapsedFrom) {
    $from = [double]$session.elapsedFrom
    $to = if ($null -ne $session.elapsedTo) { [double]$session.elapsedTo } else { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
    $label = [string]$session.elapsedLabel
    $time = Format-Elapsed (($to - $from) / 1000)
    if ([string]::IsNullOrWhiteSpace($label)) { $elapsed = $time } else { $elapsed = ('{0} {1}' -f $label, $time) }
  }
  $script:StateLine.Text = if ($elapsed) { ('{0}   {1}' -f $stateText, $elapsed) } else { $stateText }

  $detail = [string]$session.detail
  if ([string]::IsNullOrWhiteSpace($detail)) { $detail = [string]$event.text }
  $script:Detail.Text = $detail

  Apply-Position
  $script:CardShift.Y = -14
  $anim = New-Object System.Windows.Media.Animation.DoubleAnimation -ArgumentList @(-14.0, 0.0)
  $anim.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(150))
  $ease = New-Object System.Windows.Media.Animation.CubicEase
  $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
  $anim.EasingFunction = $ease
  $script:CardShift.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $anim)

  $script:Shown = $true
  $script:ShownAt = [DateTime]::Now
  $script:ShownKind = [string]$event.kind
  $script:ShownSid = $sid
}

function Update-GameMode {
  $code = 0
  try { $code = [HudStatus.Native]::CheckFullscreen() } catch { $code = 0 }
  $active = ($code -eq 1)
  if ($active -eq $script:GameMode) { return }
  $script:GameMode = $active
  if ($active) { Hide-Popup }
  Write-HudLog ($(if ($active) { 'game mode on' } else { 'game mode off' }))
}

function Send-Open([string]$id) {
  if ([string]::IsNullOrEmpty($OpenUrl) -or [string]::IsNullOrEmpty($id)) { return }
  try {
    $url = $OpenUrl + '?session=' + [System.Uri]::EscapeDataString($id)
    Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 2 | Out-Null
  } catch {
    Write-HudLog ('open request failed: ' + $_.Exception.Message)
  }
  Focus-Host
}

function Focus-Host {
  try {
    $candidates = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -and ($_.ProcessName -match 'DeepSeek|dsh')
      })
    if ($candidates.Count -eq 0) { return }
    $target = $candidates[0].MainWindowHandle
    if ([HudStatus.Native]::IsIconic($target)) { [void][HudStatus.Native]::ShowWindow($target, 9) }
    # A synthetic ALT tap releases the foreground lock so the window can be raised
    # without un-maximising it.
    [HudStatus.Native]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [HudStatus.Native]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    [void][HudStatus.Native]::SetForegroundWindow($target)
  } catch {
    Write-HudLog ('focus failed: ' + $_.Exception.Message)
  }
}

function Handle-Status($snapshot) {
  if ($null -eq $snapshot) { return }
  $script:Snapshot = $snapshot
  if ($null -ne $snapshot.popup) { $script:PopupEnabled = [bool]$snapshot.popup }
  if ($null -ne $snapshot.popupMs) { $script:PopupMs = [int]$snapshot.popupMs }

  $event = $snapshot.event
  if ($event -and $event.at) {
    $at = [double]$event.at
    if ($at -ne $script:LastEventAt) {
      $script:LastEventAt = $at
      if ($script:PopupEnabled -and -not $script:GameMode) { Show-Popup $snapshot $event }
    }
  }

  if (-not $script:Shown) { return }

  $now = [DateTime]::Now
  if ($script:ShownKind -eq 'waiting') {
    # Stay until the question is answered: the session leaves the waiting state.
    $stillWaiting = $false
    foreach ($item in @($snapshot.sessions)) {
      if ([string]$item.id -eq $script:ShownSid) {
        if ([string]$item.state -eq 'waiting') { $stillWaiting = $true }
        break
      }
    }
    if (-not $stillWaiting -and ($now - $script:ShownAt).TotalMilliseconds -gt 1200) { Hide-Popup }
  } elseif (($now - $script:ShownAt).TotalMilliseconds -gt $script:PopupMs) {
    Hide-Popup
  }
}

$script:Card.Add_MouseLeftButtonUp({
    param($sender, $e)
    $e.Handled = $true
    $sid = $script:ShownSid
    Hide-Popup
    if ($sid) { Send-Open $sid }
  })

$script:Card.Add_MouseRightButtonUp({
    param($sender, $e)
    $e.Handled = $true
    Hide-Popup
  })

$script:Window.Add_Loaded({
    try {
      $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
      $handle = $helper.Handle
      $ex = [HudStatus.Native]::GetWindowLong($handle, -20)
      $ex = $ex -bor 0x00000080 -bor 0x08000000
      [void][HudStatus.Native]::SetWindowLong($handle, -20, $ex)
      [void][HudStatus.Native]::SetWindowPos($handle, [IntPtr]::Zero, 0, 0, 0, 0, 0x0227)
    } catch {
      Write-HudLog ('window style failed: ' + $_.Exception.Message)
    }
    Apply-Position
    if (-not $script:Shown) { $script:Window.Top = $HIDDEN_TOP }
  })

# 60ms loop: fast signal poll, slower status refresh, popup deadlines.
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(60)
$timer.Add_Tick({
    try {
      $script:Tick += 1

      if (($script:Tick % 10) -eq 1) { Update-GameMode }

      $signalChanged = $false
      try {
        if (Test-Path -LiteralPath $script:SignalPath) {
          $raw = Read-Shared $script:SignalPath
          if (-not [string]::IsNullOrWhiteSpace($raw) -and $raw -ne $script:SignalSeen) {
            $script:SignalSeen = $raw
            $signalChanged = $true
          }
        }
      } catch {}

      if ($signalChanged -or (($script:Tick % 5) -eq 0)) {
        Handle-Status (Read-Status)
      }
    } catch {
      Write-HudLog ('tick failed: ' + $_.Exception.Message)
    }
  })
$timer.Start()

Handle-Status (Read-Status)
Write-HudLog 'hud started'

try {
  [void]$script:Window.ShowDialog()
} catch {
  Write-HudLog ('window failed: ' + $_.Exception.Message)
}

$timer.Stop()
Write-HudLog 'hud closed'
