param(
  [string]$OutDir = '',
  [int]$TimeoutSeconds = 120,
  [switch]$FullScreen,
  [int]$DelaySeconds = 0,
  # Resident mode: stay alive, take commands from stdin, one overlay per command.
  # A cold powershell.exe costs ~1.2s before any pixel is grabbed; keeping the
  # process (and its compiled types) warm is what makes the button feel instant.
  [switch]$Serve,
  # Host process to watch: if it dies, a full-screen overlay must not survive it.
  [int]$ParentPid = 0,
  # System-wide hotkey spec ('alt+shift+s') or 'off' for window-only capture.
  [string]$Hotkey = 'off',
  # Floating ball: 'on' keeps a small always-on-top button on the desktop that
  # starts a capture with one click, 'off' removes it.
  [string]$Float = 'on'
)

$ErrorActionPreference = 'Stop'

# Keep captured pixels and overlay coordinates aligned on scaled displays.
# System-DPI awareness only survives a single scaling factor: on a laptop panel
# at 150% plus an external 100% monitor, hover rectangles drift and the captured
# frame comes back scaled. Prefer per-monitor v2 and fall back on older builds
# (the call is a no-op once the process already carries an awareness setting).
try {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DshDpi {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public static void Enable() {
    try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
    try { SetProcessDPIAware(); } catch { }
  }
}
'@ -ErrorAction Stop
  [DshDpi]::Enable()
} catch { }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# System-wide hotkey: a separate STA thread owns a hidden window so RegisterHotKey
# works while the resident loop sits blocked on stdin. A press just prints HOTKEY;
# the host turns that into one capture, so the gesture behaves exactly like the
# button while another app has focus.
try {
  Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class DshHotkey {
  private const int WM_HOTKEY = 0x0312;
  private const int HOTKEY_ID = 0x4451;
  [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, int fsModifiers, int vk);
  [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

  private sealed class Pump : Form {
    protected override void WndProc(ref Message m) {
      if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == HOTKEY_ID) {
        try { Console.Out.WriteLine("HOTKEY"); Console.Out.Flush(); } catch { }
        return;
      }
      base.WndProc(ref m);
    }
  }

  private static Pump pump;
  private static System.Threading.Thread thread;
  private static int currentMods = -1;
  private static int currentKey = -1;
  // Last registration outcome, so PowerShell can report it instead of guessing.
  public static string Last = "none";

  public static void Start(int modifiers, int key) {
    // The renderer re-pushes its stored combo on every load; rebinding the same
    // keys would race with the old pump and lose the registration.
    if (pump != null && currentMods == modifiers && currentKey == key) {
      Last = "on";
      return;
    }
    Stop();
    Last = "pending";
    var form = new Pump();
    form.FormBorderStyle = FormBorderStyle.None;
    form.ShowInTaskbar = false;
    form.Opacity = 0;
    form.Width = 1;
    form.Height = 1;
    form.StartPosition = FormStartPosition.Manual;
    form.Location = new System.Drawing.Point(-4000, -4000);
    var runner = new System.Threading.Thread(delegate() {
      try {
        form.Handle.ToString();
        bool ok = RegisterHotKey(form.Handle, HOTKEY_ID, modifiers, key);
        Last = ok ? "on" : "fail";
        try { Console.Out.WriteLine(ok ? "HOTKEYSTATE|on" : "HOTKEYSTATE|fail"); Console.Out.Flush(); } catch { }
        Application.Run(form);
      } catch (Exception error) {
        Last = "error:" + error.GetType().Name;
      }
    });
    runner.IsBackground = true;
    runner.SetApartmentState(System.Threading.ApartmentState.STA);
    currentMods = modifiers;
    currentKey = key;
    thread = runner;
    runner.Start();
    pump = form;
  }

  public static void Stop() {
    var form = pump;
    pump = null;
    var runner = thread;
    thread = null;
    currentMods = -1;
    currentKey = -1;
    Last = "off";
    if (form == null) { return; }
    try {
      // Synchronous: the next Start must not race the old registration away.
      form.Invoke(new Action(delegate() {
        try { UnregisterHotKey(form.Handle, HOTKEY_ID); } catch { }
        Application.ExitThread();
      }));
    } catch { }
    try { if (runner != null) runner.Join(500); } catch { }
  }
}
'@ -ErrorAction Stop
} catch { }

# Floating ball: a 48px disc pinned above every window that starts a capture on
# one click, so a shot is one gesture away even when DSH sits behind another app.
# It runs on its own STA thread - the resident loop is blocked on stdin - and it
# never activates, because taking focus would pull DSH forward only to have it
# hidden again by the capture.
try {
  Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class DshFloat {
  private const int WS_EX_NOACTIVATE = 0x08000000;
  private const int WS_EX_TOOLWINDOW = 0x00000080;
  private const int WS_EX_TOPMOST = 0x00000008;
  [DllImport("user32.dll")] private static extern IntPtr SetCapture(IntPtr hWnd);
  [DllImport("user32.dll")] private static extern bool ReleaseCapture();

  private static string posFile;
  private static string flagFile;
  private static Ball ball;
  private static System.Threading.Thread thread;
  private static bool suspended;

  public static string Last = "none";

  private sealed class Ball : Form {
    public bool UserVisible = true;
    private bool dragging;
    private bool moved;
    private Point grabCursor;
    private Point grabOrigin;
    private bool hover;
    private ContextMenuStrip popup;

    public Ball() {
      FormBorderStyle = FormBorderStyle.None;
      StartPosition = FormStartPosition.Manual;
      ShowInTaskbar = false;
      TopMost = true;
      AutoScaleMode = AutoScaleMode.None;
      DoubleBuffered = true;
      SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
      Size = new Size(48, 48);
      Opacity = 0.95;
      Cursor = Cursors.Hand;
      // Held as a field rather than assigned to Form.ContextMenuStrip: this window
      // never activates, so the shell's WM_CONTEXTMENU path does not fire reliably
      // and the menu is raised by hand from the right button instead.
      popup = new ContextMenuStrip();
      popup.Items.Add("隐藏悬浮球", null, delegate { HideByUser(); });
    }

    protected override CreateParams CreateParams {
      get {
        var cp = base.CreateParams;
        cp.ExStyle |= WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST;
        return cp;
      }
    }

    // WinForms still rescales a form to the monitor DPI once the handle exists,
    // even with AutoScaleMode.None on this build. The ball must stay 48 physical
    // pixels to sit next to the toolbar icons at the same visual size.
    protected override void OnHandleCreated(EventArgs e) {
      base.OnHandleCreated(e);
      if (Width != 48 || Height != 48) { Size = new Size(48, 48); }
    }

    protected override void OnResize(EventArgs e) {
      base.OnResize(e);
      using (var path = new GraphicsPath()) {
        path.AddEllipse(0, 0, Width, Height);
        var old = Region;
        Region = new Region(path);
        if (old != null) { old.Dispose(); }
      }
    }

    protected override void OnPaint(PaintEventArgs e) {
      var g = e.Graphics;
      g.SmoothingMode = SmoothingMode.AntiAlias;
      g.PixelOffsetMode = PixelOffsetMode.HighQuality;
      using (var path = new GraphicsPath()) {
        path.AddEllipse(0, 0, Width - 1, Height - 1);
        using (var brush = new SolidBrush(hover ? Color.White : Color.FromArgb(246, 248, 250))) {
          g.FillPath(brush, path);
        }
        using (var pen = new Pen(Color.FromArgb(206, 212, 219), 1f)) {
          g.DrawPath(pen, path);
        }
      }
      var ink = Color.FromArgb(38, 43, 51);
      using (var pen = new Pen(ink, 1.6f)) {
        pen.LineJoin = LineJoin.Round;
        using (var body = new GraphicsPath()) {
          body.AddArc(11, 16, 6, 6, 180, 90);
          body.AddArc(31, 16, 6, 6, 270, 90);
          body.AddArc(31, 30, 6, 6, 0, 90);
          body.AddArc(11, 30, 6, 6, 90, 90);
          body.CloseFigure();
          g.DrawPath(pen, body);
        }
        g.DrawLines(pen, new PointF[] { new PointF(18f, 16f), new PointF(19.6f, 12.6f), new PointF(28.4f, 12.6f), new PointF(30f, 16f) });
        g.DrawEllipse(pen, 19.4f, 19.4f, 9.2f, 9.2f);
        using (var dot = new SolidBrush(ink)) { g.FillEllipse(dot, 23.2f, 23.2f, 2.4f, 2.4f); }
      }
    }

    protected override void OnMouseDown(MouseEventArgs e) {
      if (e.Button == MouseButtons.Left) {
        dragging = true;
        moved = false;
        grabCursor = Cursor.Position;
        grabOrigin = Location;
        SetCapture(Handle);
      }
      base.OnMouseDown(e);
    }

    protected override void OnMouseMove(MouseEventArgs e) {
      if (dragging) {
        var now = Cursor.Position;
        var dx = now.X - grabCursor.X;
        var dy = now.Y - grabCursor.Y;
        if (!moved && (Math.Abs(dx) > 4 || Math.Abs(dy) > 4)) { moved = true; }
        if (moved) { Location = new Point(grabOrigin.X + dx, grabOrigin.Y + dy); }
      }
      base.OnMouseMove(e);
    }

    protected override void OnMouseUp(MouseEventArgs e) {
      if (e.Button == MouseButtons.Left && dragging) {
        dragging = false;
        ReleaseCapture();
        if (moved) { DshFloat.SavePos(Location); } else { Fire(); }
      }
      if (e.Button == MouseButtons.Right) {
        try { popup.Show(Cursor.Position); } catch { }
      }
      base.OnMouseUp(e);
    }

    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }

    // One click, one gesture: the host turns this line into a capture on the
    // same path as the hotkey, so both entries behave identically downstream.
    private void Fire() {
      try { Console.Out.WriteLine("FLOAT"); Console.Out.Flush(); } catch { }
    }

    private void HideByUser() {
      UserVisible = false;
      Hide();
      WriteFlag(false);
      try { Console.Out.WriteLine("FLOATSTATE|off"); Console.Out.Flush(); } catch { }
    }
  }

  public static void Start(bool visible) {
    if (ball != null) { SetVisible(visible); return; }
    var temp = Path.GetTempPath();
    posFile = Path.Combine(temp, "dsh-screenshot-float-pos.txt");
    flagFile = Path.Combine(temp, "dsh-screenshot-float.txt");
    var form = new Ball();
    form.UserVisible = visible;
    form.Location = LoadPos(form.Size);
    ball = form;
    Last = "pending";
    var runner = new System.Threading.Thread(delegate() {
      try {
        form.Handle.ToString();
        Last = "on";
        if (!form.UserVisible) { form.Hide(); }
        try { Console.Out.WriteLine("FLOATSTATE|ok|on"); Console.Out.Flush(); } catch { }
        Application.Run(form);
      } catch (Exception error) {
        Last = "error:" + error.GetType().Name;
      }
    });
    runner.IsBackground = true;
    runner.SetApartmentState(System.Threading.ApartmentState.STA);
    thread = runner;
    runner.Start();
  }

  public static void SetVisible(bool visible) {
    var form = ball;
    Last = visible ? "on" : "off";
    if (form == null) { return; }
    try {
      form.Invoke(new Action(delegate() {
        form.UserVisible = visible;
        if (visible) {
          if (!suspended) { form.Show(); form.TopMost = true; }
        } else {
          form.Hide();
        }
        WriteFlag(visible);
      }));
    } catch { }
  }

  // The ball floats above everything, so it steps out of the frame for the grab
  // and comes back afterwards - unless the user hid it on purpose.
  public static void Suspend() {
    var form = ball;
    if (form == null || suspended) { return; }
    suspended = true;
    try { form.Invoke(new Action(delegate() { if (form.UserVisible) { form.Hide(); } })); } catch { }
  }

  public static void Resume() {
    var form = ball;
    if (form == null || !suspended) { return; }
    suspended = false;
    try { form.Invoke(new Action(delegate() { if (form.UserVisible) { form.Show(); form.TopMost = true; } })); } catch { }
  }

  public static void Stop() {
    var form = ball;
    var runner = thread;
    ball = null;
    thread = null;
    suspended = false;
    Last = "off";
    if (form == null) { return; }
    try { form.Invoke(new Action(delegate() { Application.ExitThread(); })); } catch { }
    try { if (runner != null) { runner.Join(500); } } catch { }
  }

  private static Point LoadPos(Size size) {
    var area = Screen.PrimaryScreen.WorkingArea;
    var fallback = new Point(area.Right - 48 - 40, area.Bottom - 48 - 120);
    try {
      if (File.Exists(posFile)) {
        var parts = File.ReadAllText(posFile).Trim().Split(',');
        int x, y;
        if (parts.Length == 2 && int.TryParse(parts[0], out x) && int.TryParse(parts[1], out y)) {
          return Clamp(new Point(x, y), size);
        }
      }
    } catch { }
    return fallback;
  }

  private static Point Clamp(Point p, Size size) {
    var area = SystemInformation.VirtualScreen;
    var x = Math.Max(area.Left, Math.Min(p.X, area.Right - size.Width));
    var y = Math.Max(area.Top, Math.Min(p.Y, area.Bottom - size.Height));
    return new Point(x, y);
  }

  internal static void SavePos(Point p) {
    try { File.WriteAllText(posFile, p.X + "," + p.Y); } catch { }
  }

  private static void WriteFlag(bool visible) {
    try { if (flagFile != null) { File.WriteAllText(flagFile, visible ? "on" : "off"); } } catch { }
  }
}
'@ -ErrorAction Stop
} catch { }


# Bind (or unbind) the global hotkey from a spec such as 'alt+shift+s'.
# The outcome also lands in a temp file, so a binding that quietly fails (usually
# another app already owning the combo) is visible without a console attached.
$script:HotkeyStateFile = Join-Path ([IO.Path]::GetTempPath()) 'dsh-screenshot-hotkey.txt'
function Write-HotkeyState([string]$Spec, [string]$State) {
  try { [IO.File]::WriteAllText($script:HotkeyStateFile, "spec=$Spec state=$State`n") } catch { }
}

function Set-Hotkey {
  param([string]$Spec = 'off')
  try {
    if ([string]::IsNullOrWhiteSpace($Spec) -or $Spec.Trim() -eq 'off') {
      [DshHotkey]::Stop()
      Write-HotkeyState $Spec 'off'
      return
    }
    $mods = 0
    $vk = 0
    foreach ($part in $Spec.ToLowerInvariant().Split('+')) {
      switch ($part.Trim()) {
        'ctrl' { $mods = $mods -bor 2 }
        'control' { $mods = $mods -bor 2 }
        'alt' { $mods = $mods -bor 1 }
        'shift' { $mods = $mods -bor 4 }
        'win' { $mods = $mods -bor 8 }
        default { if ($part.Trim().Length -eq 1) { $vk = [int][char]$part.Trim().ToUpperInvariant() } }
      }
    }
    if ($vk -eq 0 -or $mods -eq 0) {
      [DshHotkey]::Stop()
      Write-HotkeyState $Spec 'invalid'
      return
    }
    [void][DshHotkey]::Start($mods, $vk)
    # Registration happens on the pump thread a moment later; wait for a verdict.
    for ($i = 0; $i -lt 20; $i++) {
      if ([DshHotkey]::Last -ne 'pending') { break }
      Start-Sleep -Milliseconds 25
    }
    Write-HotkeyState $Spec ([DshHotkey]::Last)
  } catch {
    Write-HotkeyState $Spec ('exception:' + $_.Exception.GetType().Name)
  }
}

# Show or hide the floating ball. The outcome lands in a temp file for the same
# reason the hotkey does: a helper has no console anyone can read.
$script:FloatStateFile = Join-Path ([IO.Path]::GetTempPath()) 'dsh-screenshot-float-state.txt'
function Write-FloatState([string]$Mode, [string]$Detail = '') {
  try { [IO.File]::WriteAllText($script:FloatStateFile, "float=$Mode $Detail`n") } catch { }
}

function Set-Float {
  param([string]$Mode = 'on')
  try {
    if ([string]::IsNullOrWhiteSpace($Mode) -or $Mode.Trim() -eq 'off') {
      [DshFloat]::SetVisible($false)
      Write-FloatState 'off'
      return
    }
    [DshFloat]::Start($true)
    [DshFloat]::SetVisible($true)
    Write-FloatState 'on' ([DshFloat]::Last)
  } catch {
    Write-FloatState 'exception' ('msg=' + $_.Exception.Message)
  }
}


# Window P/Invoke used to enumerate and filter top-level windows for hover
# selection. Hit testing runs against the cached z-order list; the overlay form
# is never moved or hidden at runtime.
try {
  Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct DshRect { public int Left; public int Top; public int Right; public int Bottom; }
public struct DshPoint { public int X; public int Y; }
public delegate bool DshEnumProc(IntPtr hWnd, IntPtr lParam);
public static class DshWin {
  [DllImport("user32.dll")] public static extern bool EnumWindows(DshEnumProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out DshRect lpRect);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(DshPoint p);
  [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, IntPtr processId);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);

  // Raise a window even though the foreground lock would normally refuse it -
  // this runs while the overlay still owns the foreground, so borrowing the
  // foreground thread's input queue for the call is enough.
  public static bool Activate(IntPtr hwnd) {
    if (hwnd == IntPtr.Zero) return false;
    IntPtr foreground = GetForegroundWindow();
    if (foreground == hwnd) return true;
    uint foregroundThread = GetWindowThreadProcessId(foreground, IntPtr.Zero);
    uint self = GetCurrentThreadId();
    bool attached = false;
    try {
      if (foregroundThread != 0 && foregroundThread != self) {
        attached = AttachThreadInput(self, foregroundThread, true);
      }
      if (IsIconic(hwnd)) {
        ShowWindow(hwnd, 9);
      } else if (!IsWindowVisible(hwnd)) {
        // Hidden to the tray: a foreground call alone would do nothing.
        ShowWindow(hwnd, 5);
        ShowWindow(hwnd, 8);
      }
      BringWindowToTop(hwnd);
      return SetForegroundWindow(hwnd);
    } finally {
      if (attached) { AttachThreadInput(self, foregroundThread, false); }
    }
  }
}
'@ -ErrorAction Stop
} catch { }

# Confirming a capture should leave the user looking at DSH, not at whatever app
# happened to be in front when the hotkey fired. The host window is located via
# the parent pid the plugin started us with, falling back to any visible DSH
# window when the parent turns out to be a windowless helper process.
function Find-HostWindow {
  if ($ParentPid -gt 0) {
    try {
      $handle = [System.Diagnostics.Process]::GetProcessById($ParentPid).MainWindowHandle
      if ($handle -ne [IntPtr]::Zero) { return $handle }
    } catch { }
  }
  # Last resort: the host window carries the product name in its title, and
  # enumerating top-level windows is not subject to the per-process access rules
  # that make MainWindowHandle unreliable from a helper.
  try {
    $script:probeHwnd = [IntPtr]::Zero
    $probe = {
      param($hwnd, $unused)
      $length = [DshWin]::GetWindowTextLength($hwnd)
      if ($length -lt 6) { return $true }
      $builder = New-Object System.Text.StringBuilder ($length + 2)
      [void][DshWin]::GetWindowText($hwnd, $builder, $builder.Capacity)
      if ($builder.ToString() -like '*DeepSeek Harness*') {
        $script:probeHwnd = $hwnd
        return $false
      }
      return $true
    }
    [void][DshWin]::EnumWindows([DshEnumProc]$probe, [IntPtr]::Zero)
    if ($script:probeHwnd -ne [IntPtr]::Zero) { return $script:probeHwnd }
  } catch { }
  return [IntPtr]::Zero
}

function Activate-HostWindow {
  $report = 'none'
  try {
    $handle = Find-HostWindow
    $ok = [DshWin]::Activate($handle)
    $report = "hwnd=$handle ok=$ok parent=$ParentPid procs=$(@(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue).Count)"
  } catch {
    $report = 'exception:' + $_.Exception.Message
  }
  # Kept on disk because the overlay is closing and nobody is watching stdout.
  try {
    [IO.File]::WriteAllText((Join-Path ([IO.Path]::GetTempPath()) 'dsh-screenshot-activate.txt'), $report + "`n")
  } catch { }
}

# The window you capture from must not be part of the picture, so it steps aside
# for the grab and comes back when the overlay is done - the way capture tools
# behave. Hidden/minimised hosts are left alone: they are already out of frame.
function Hide-HostWindow {
  # The ball floats above everything, so it would be inside the shot as well.
  try { [DshFloat]::Suspend() } catch { }
  try {
    $handle = Find-HostWindow
    if ($handle -eq [IntPtr]::Zero) { return }
    $script:hostWindow = $handle
    if (-not [DshWin]::IsWindowVisible($handle)) { return }
    if ([DshWin]::IsIconic($handle)) { return }
    [void][DshWin]::ShowWindow($handle, 0)
    $script:hostHidden = $true
    # Give the desktop a beat to repaint where the window used to be.
    Start-Sleep -Milliseconds 220
  } catch { }
}

function Restore-HostWindow {
  try { [DshFloat]::Resume() } catch { }
  if (-not $script:hostHidden) { return }
  $script:hostHidden = $false
  try {
    $handle = $script:hostWindow
    if ($handle -eq [IntPtr]::Zero) { $handle = Find-HostWindow }
    if ($handle -ne [IntPtr]::Zero -and -not [DshWin]::IsWindowVisible($handle)) {
      [void][DshWin]::ShowWindow($handle, 5)
    }
  } catch { }
}

$script:hostWindow = [IntPtr]::Zero
$script:hostHidden = $false

# This file is saved as UTF-8 with BOM on purpose: Windows PowerShell 5.1 decodes
# BOM-less scripts as ANSI (GBK on zh-CN) and would mangle every literal below.

# Toolbar labels, the wording this capture-bar family uses.
$script:labelCopy = '复制'
$script:labelCopied = '已复制'
$script:labelCancel = '取消'
$script:labelInsert = '插入对话'

# --- Annotation ----------------------------------------------------------
# Drawing happens over the frozen frame before it becomes an attachment: one
# transparent, screen-sized layer holds every stroke in screen coordinates, so
# the region can still be dragged and resized underneath the marks. 'move' is
# the default tool - a fresh region stays draggable by its body, exactly as
# before; picking a drawing tool takes the body drag over until it is cleared.
$script:tool = 'move'
$script:penColors = @(
  [System.Drawing.Color]::FromArgb(255, 224, 59, 59),
  [System.Drawing.Color]::FromArgb(255, 245, 197, 66),
  [System.Drawing.Color]::FromArgb(255, 59, 125, 216),
  [System.Drawing.Color]::FromArgb(255, 31, 35, 41),
  [System.Drawing.Color]::FromArgb(255, 255, 255, 255)
)
$script:penColorIndex = 0
# Stroke weight and mosaic coarseness cycle on right-click, so the bar keeps one
# button per tool instead of six extra pickers.
$script:penWidths = @(2, 3, 6)
$script:penWidthIndex = 1
$script:mosaicBlocks = @(5, 8, 14)
$script:mosaicIndex = 1
$script:widthLabels = @('细', '中', '粗')
# Step numbering: each click drops the next integer on the region.
$script:numberNext = 1
# Each stroke: @{ Kind; Color; Width; Points; Rect }. A mosaic keeps its rect
# and re-samples the frozen frame on every replay instead of storing pixels.
$script:strokes = New-Object System.Collections.ArrayList
$script:inkBmp = $null
$script:inkG = $null
$script:drawing = $false
$script:drawStart = New-Object System.Drawing.Point(0, 0)
$script:drawEnd = New-Object System.Drawing.Point(0, 0)
$script:drawPoints = New-Object System.Collections.ArrayList

function Get-PenColor {
  return $script:penColors[$script:penColorIndex]
}

function Get-PenWidth {
  return [single][Math]::Max(2, (S $script:penWidths[$script:penWidthIndex]))
}

function Get-MosaicBlock {
  return [int][Math]::Max(3, (S $script:mosaicBlocks[$script:mosaicIndex]))
}

# Hover text carries the live档位, which is how right-click stays discoverable.
function Get-ToolLabel {
  param([string]$key)
  if ($key -eq 'pen') { return ('画笔 · ' + $script:widthLabels[$script:penWidthIndex] + '（右键切）') }
  if ($key -eq 'mosaic') { return ('马赛克 · ' + $script:widthLabels[$script:mosaicIndex] + '（右键切）') }
  if ($script:toolLabels.ContainsKey($key)) { return $script:toolLabels[$key] }
  return $key
}

# Rebuild the transparent layer: every stroke replays in screen coordinates,
# which is what undo needs after a stroke has already been painted into it.
function Reset-Annotation {
  if ($null -ne $script:textBox) { Commit-TextEditor $false }
  $script:strokes = New-Object System.Collections.ArrayList
  $script:numberNext = 1
  $script:drawing = $false
  $script:drawStart = New-Object System.Drawing.Point(0, 0)
  $script:drawEnd = New-Object System.Drawing.Point(0, 0)
  $script:drawPoints = New-Object System.Collections.ArrayList
  if ($null -ne $script:inkG) { try { $script:inkG.Dispose() } catch { } }
  if ($null -ne $script:inkBmp) { try { $script:inkBmp.Dispose() } catch { } }
  $script:inkBmp = New-Object System.Drawing.Bitmap($script:vs.Width, $script:vs.Height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $script:inkG = [System.Drawing.Graphics]::FromImage($script:inkBmp)
  $script:inkG.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $script:inkG.Clear([System.Drawing.Color]::Transparent)
}

# Painting resources live for the whole process: a resident helper pays their
# construction once instead of per click. Fonts are declared in pixels rather
# than points so the chrome keeps its measured size at any display scaling.
$script:chipFont = New-Object System.Drawing.Font('Microsoft YaHei UI', 15, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
$script:labelFont = New-Object System.Drawing.Font('Microsoft YaHei UI', 14, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
# Digits inside the step badges: semi-bold so a "6" still reads at 24px diameter.
$script:numFont = New-Object System.Drawing.Font('Microsoft YaHei UI', 14, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
# Free text labels: slightly larger than the chip text so a comment reads at a glance.
$script:textFont = New-Object System.Drawing.Font('Microsoft YaHei UI', 16, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
$script:textBox = $null
$script:textPoint = New-Object System.Drawing.Point(0, 0)

# Chrome is authored in logical pixels and painted in physical ones: the desktop
# here is physical-pixel space, so every size below runs through S() using the
# display scale measured when the overlay opens (150% -> 1.5).
$script:scale = 1.0
function S {
  param([double]$v)
  return [int][Math]::Round($v * $script:scale)
}

# Palette: near-black ink on white cards, hairline #E5E6EB boundaries.
$script:inkColor = [System.Drawing.Color]::FromArgb(255, 31, 35, 41)
$script:inkBrush = New-Object System.Drawing.SolidBrush($script:inkColor)
$script:whiteBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
$script:shadowBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(30, 0, 0, 0))
$script:hoverBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 242, 243, 245))
# Selected tool: a pale tint of the brand blue, flat like the other items.
$script:toolActiveBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 235, 242, 252))
# The unselected desktop is knocked back by half, the usual capture-tool treatment.
$script:dimBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(128, 0, 0, 0))
$script:chipBorderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 229, 230, 235), 1)
$script:dividerPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 221, 224, 230), 1)
$script:iconPen = New-Object System.Drawing.Pen($script:inkColor, 1.4)

# Selection outline: dark dashes around the region, the rest of the desktop
# dimmed underneath.
$script:accentPen = New-Object System.Drawing.Pen($script:inkColor, 1)
$script:accentPen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
$script:accentPen.DashPattern = @([single]4, [single]3)

# Round handles: white fill, hairline outline.
$script:handleBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
$script:handlePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 68, 72, 80), 1)

# Re-derive every scaled resource for the display the overlay landed on.
function Set-UiScale {
  param([double]$factor)
  if ($factor -lt 1) { $factor = 1 }
  $script:scale = $factor
  if ($null -ne $script:chipFont) { try { $script:chipFont.Dispose() } catch { } }
  if ($null -ne $script:labelFont) { try { $script:labelFont.Dispose() } catch { } }
  if ($null -ne $script:numFont) { try { $script:numFont.Dispose() } catch { } }
  if ($null -ne $script:textFont) { try { $script:textFont.Dispose() } catch { } }
  $script:chipFont = New-Object System.Drawing.Font('Microsoft YaHei UI', ([single](15 * $factor)), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
  $script:labelFont = New-Object System.Drawing.Font('Microsoft YaHei UI', ([single](14 * $factor)), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
  $script:numFont = New-Object System.Drawing.Font('Microsoft YaHei UI', ([single](14 * $factor)), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
  $script:textFont = New-Object System.Drawing.Font('Microsoft YaHei UI', ([single](16 * $factor)), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
  $script:accentPen.Width = [single][Math]::Max(1, [Math]::Round(1.4 * $factor))
  $script:accentPen.DashPattern = @([single]2.5, [single]2.5)
  $script:iconPen.Width = [single](1.4 * $factor)
  $script:handlePen.Width = [single][Math]::Max(1, [Math]::Round(0.7 * $factor))
  $script:chipBorderPen.Width = 1
  $script:dividerPen.Width = 1
}

$script:centerFormat = New-Object System.Drawing.StringFormat
$script:centerFormat.Alignment = [System.Drawing.StringAlignment]::Center
$script:centerFormat.LineAlignment = [System.Drawing.StringAlignment]::Center
$script:centerFormat.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap

# Classes that are shell / IME / widget backdrops, never a capture target.
$excludeClasses = @(
  'Progman', 'WorkerW', 'Shell_TrayWnd', 'Shell_SecondaryTrayWnd',
  'IPHlpAPI', 'MsgWnd', 'CEF-OSC-WIDGET', 'Windows.UI.Core.CoreWindow',
  'Intermediate D3D Window', 'Chrome_RenderWidgetHostHWND', 'CiceroUIWndFrame'
)

# Per-capture state. Everything is $script: scoped because the form handlers are
# scriptblocks that run after this frame has left the caller's local scope.
$script:vs = $null
$script:bmp = $null
$script:measureG = $null
$script:copiedAt = 0
$script:form = $null
$script:overlayHwnd = [IntPtr]::Zero
$script:windows = New-Object System.Collections.ArrayList
$script:tick = 0
$script:timeout = 120
$script:parentPid = $ParentPid

function Reset-GestureState {
  $script:sel = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
  $script:origin = New-Object System.Drawing.Point(0, 0)
  $script:pressed = $false
  $script:dragged = $false
  $script:downWindow = $null
  $script:committed = $false
  # idle | selecting | adjust
  $script:phase = 'idle'
  # none | window | drag
  $script:mode = 'none'
  $script:hoverTitle = ''
  # drag inside the selection, or a handle
  $script:adjustMode = ''
  $script:resizeEdge = ''
  $script:resizeStart = New-Object System.Drawing.Point(0, 0)
  $script:resizeStartRect = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
  $script:moveStart = New-Object System.Drawing.Point(0, 0)
  $script:moveStartRect = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
  $script:hoverButton = ''
}

function Test-ParentAlive {
  if ($script:parentPid -le 0) { return $true }
  try {
    $null = [System.Diagnostics.Process]::GetProcessById($script:parentPid)
    return $true
  } catch {
    return $false
  }
}

function Test-FilteredWindow {
  param([IntPtr]$hWnd)
  if ($hWnd -eq $script:overlayHwnd) { return $true }
  if (-not [DshWin]::IsWindowVisible($hWnd)) { return $true }

  $r = New-Object DshRect
  if (-not [DshWin]::GetWindowRect($hWnd, [ref]$r)) { return $true }
  $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
  if ($w -lt 40 -or $h -lt 30) { return $true }

  $cls = New-Object System.Text.StringBuilder(256)
  [void][DshWin]::GetClassName($hWnd, $cls, 256)
  if ($excludeClasses -contains $cls.ToString()) { return $true }

  # Tool windows (IME host, popups, floating widgets) and click-through
  # transparent windows swallow the hover hit-test but are not real targets.
  $exStyle = [DshWin]::GetWindowLong($hWnd, -20)
  if (($exStyle -band 0x80) -ne 0) { return $true }
  if (($exStyle -band 0x20) -ne 0) { return $true }

  $len = [DshWin]::GetWindowTextLength($hWnd)
  if ($len -le 0) { return $true }
  return $false
}

function Get-WindowEntry {
  param([IntPtr]$hWnd)
  $r = New-Object DshRect
  [void][DshWin]::GetWindowRect($hWnd, [ref]$r)
  $len = [DshWin]::GetWindowTextLength($hWnd)
  $title = New-Object System.Text.StringBuilder(($len + 1))
  [void][DshWin]::GetWindowText($hWnd, $title, ($len + 1))
  return [pscustomobject]@{ Hwnd = $hWnd; Rect = $r; Title = $title.ToString() }
}

$script:enumProc = [DshEnumProc]{
  param($hWnd, $lParam)
  if (Test-FilteredWindow $hWnd) { return $true }
  [void]$script:windows.Add((Get-WindowEntry $hWnd))
  return $true
}

# Hit test against the cached z-order list. We deliberately do NOT move or hide
# the overlay to call WindowFromPoint: toggling Bounds / visibility pumps a
# repaint on every mouse move and makes the overlay flash.
function Resolve-Window {
  param([int]$px, [int]$py)
  $vs = $script:vs
  foreach ($w in $script:windows) {
    $r = $w.Rect
    $lx = $r.Left - $vs.X; $ly = $r.Top - $vs.Y
    $rx = $r.Right - $vs.X; $ry = $r.Bottom - $vs.Y
    if ($px -ge $lx -and $px -le $rx -and $py -ge $ly -and $py -le $ry) {
      return $w
    }
  }
  return $null
}

function Set-WindowSelection {
  param($w)
  $vs = $script:vs
  $r = $w.Rect
  $script:sel = New-Object System.Drawing.Rectangle(
    ($r.Left - $vs.X), ($r.Top - $vs.Y),
    ($r.Right - $r.Left), ($r.Bottom - $r.Top))
  $script:mode = 'window'
  $script:hoverTitle = $w.Title
}

function Get-HandlePoints {
  param($r)
  $mx = $r.X + [int]($r.Width / 2)
  $my = $r.Y + [int]($r.Height / 2)
  $rt = $r.X + $r.Width
  $bt = $r.Y + $r.Height
  return @{
    nw = @($r.X, $r.Y); n = @($mx, $r.Y); ne = @($rt, $r.Y)
    w  = @($r.X, $my);                   e  = @($rt, $my)
    sw = @($r.X, $bt);  s = @($mx, $bt); se = @($rt, $bt)
  }
}

# Handles are hit-tested by geometry rather than stored rects, so they keep
# working while the selection is being resized. Written without allocations:
# this runs on every mouse move.
function Get-HandleAt {
  param([int]$px, [int]$py)
  $sel = $script:sel
  if ($sel.Width -lt 6 -or $sel.Height -lt 6) { return '' }
  $l = $sel.X; $t = $sel.Y
  $r = $sel.X + $sel.Width; $b = $sel.Y + $sel.Height
  $mx = $l + [int]($sel.Width / 2); $my = $t + [int]($sel.Height / 2)
  $d = S 6
  if ([Math]::Abs($px - $l) -le $d -and [Math]::Abs($py - $t) -le $d) { return 'nw' }
  if ([Math]::Abs($px - $r) -le $d -and [Math]::Abs($py - $t) -le $d) { return 'ne' }
  if ([Math]::Abs($px - $l) -le $d -and [Math]::Abs($py - $b) -le $d) { return 'sw' }
  if ([Math]::Abs($px - $r) -le $d -and [Math]::Abs($py - $b) -le $d) { return 'se' }
  if ([Math]::Abs($px - $mx) -le $d -and [Math]::Abs($py - $t) -le $d) { return 'n' }
  if ([Math]::Abs($px - $mx) -le $d -and [Math]::Abs($py - $b) -le $d) { return 's' }
  if ([Math]::Abs($px - $l) -le $d -and [Math]::Abs($py - $my) -le $d) { return 'w' }
  if ([Math]::Abs($px - $r) -le $d -and [Math]::Abs($py - $my) -le $d) { return 'e' }
  return ''
}

# Toolbar geometry: a white rounded strip under
# the selection - [pen][rect][arrow][number][text][mosaic][undo][color] | [复制][取消] | [插入对话].
function Get-ToolbarLayout {
  param($r)
  $barH = S 42
  $padOuter = S 8
  $padItem = S 12
  $iconSize = S 14
  $iconGap = S 6
  $divPad = S 10
  $btn = S 30
  $btnGap = S 4
  $toolNames = @('pen', 'rect', 'arrow', 'number', 'text', 'mosaic', 'undo', 'color')

  $mg = $script:measureG
  $twCopy = [int][Math]::Ceiling($mg.MeasureString($script:labelCopy, $script:labelFont).Width)
  $twCancel = [int][Math]::Ceiling($mg.MeasureString($script:labelCancel, $script:labelFont).Width)
  $twInsert = [int][Math]::Ceiling($mg.MeasureString($script:labelInsert, $script:labelFont).Width)

  $wCopy = $padItem * 2 + $iconSize + $iconGap + $twCopy
  $wCancel = $padItem * 2 + $iconSize + $iconGap + $twCancel
  $wInsert = $padItem * 2 + $iconSize + $iconGap + $twInsert
  $wDiv = 1 + $divPad * 2
  $wTools = $btn * $toolNames.Count + $btnGap * ($toolNames.Count - 1)

  $barW = $padOuter * 2 + $wTools + $wDiv + $wCopy + $wCancel + $wDiv + $wInsert
  $x = $r.X
  $gap = S 11
  $margin = S 4
  if (($x + $barW) -gt ($script:vs.Width - $margin)) { $x = $script:vs.Width - $margin - $barW }
  if ($x -lt $margin) { $x = $margin }
  $y = $r.Y + $r.Height + $gap
  if (($y + $barH) -gt ($script:vs.Height - $margin)) { $y = $r.Y - $barH - $gap }
  if ($y -lt $margin) { $y = $margin }

  $cx = $x + $padOuter
  $ty = $y + [int](($barH - $btn) / 2)
  $tools = @{}
  foreach ($name in $toolNames) {
    $tools[$name] = New-Object System.Drawing.Rectangle($cx, $ty, $btn, $btn)
    $cx += $btn + $btnGap
  }
  $cx -= $btnGap
  $cx += $divPad
  $divider = New-Object System.Drawing.Rectangle($cx, ($y + (S 12)), 1, ($barH - (S 24)))
  $cx += 1 + $divPad
  $copy = New-Object System.Drawing.Rectangle($cx, $y, $wCopy, $barH)
  $cx += $wCopy
  $cancel = New-Object System.Drawing.Rectangle($cx, $y, $wCancel, $barH)
  $cx += $wCancel + $divPad
  $divider2 = New-Object System.Drawing.Rectangle($cx, ($y + (S 12)), 1, ($barH - (S 24)))
  $cx += 1 + $divPad
  $insert = New-Object System.Drawing.Rectangle($cx, $y, $wInsert, $barH)

  return @{
    bar      = (New-Object System.Drawing.Rectangle($x, $y, $barW, $barH))
    tools    = $tools
    copy     = $copy
    cancel   = $cancel
    divider  = $divider
    divider2 = $divider2
    insert   = $insert
  }
}

$script:toolNames = @('pen', 'rect', 'arrow', 'number', 'text', 'mosaic', 'undo', 'color')
$script:toolLabels = @{ pen = '画笔'; rect = '方框'; arrow = '箭头'; number = '序号'; text = '文字'; mosaic = '马赛克'; undo = '撤销'; color = '换色' }

# Hover hint above the tool: a white card with the tool's name, because the
# glyphs at 16px cannot carry their meaning on their own.
function Draw-ToolTip {
  param($gg, $rect, [string]$text)
  $ts = $gg.MeasureString($text, $script:labelFont)
  $padX = S 8; $padY = S 5
  $w = [int][Math]::Ceiling($ts.Width + $padX * 2)
  $h = [int][Math]::Ceiling($ts.Height + $padY * 2)
  $x = [int]($rect.X + ($rect.Width / 2)) - [int]($w / 2)
  $y = $rect.Y - $h - (S 6)
  $margin = S 4
  if ($y -lt $margin) { $y = $rect.Y + $rect.Height + (S 6) }
  if ($x -lt $margin) { $x = $margin }
  if (($x + $w) -gt ($script:vs.Width - $margin)) { $x = $script:vs.Width - $margin - $w }
  $box = New-Object System.Drawing.Rectangle($x, $y, $w, $h)
  Draw-Card $gg $box (S 6)
  $tf = New-Object System.Drawing.RectangleF(($x + $padX), ($y + $padY), ($w - $padX * 2), ($h - $padY * 2))
  $gg.DrawString($text, $script:labelFont, $script:inkBrush, $tf, $script:centerFormat)
}

# --- Text annotation ----------------------------------------------------
# Clicking with the text tool drops a real TextBox onto the overlay instead of a
# modal dialog: the overlay is borderless and topmost, so a second window would
# steal focus and hide the selection while you type.
function Show-TextEditor {
  param($owner, [int]$x, [int]$y)
  if ($null -ne $script:textBox) { return }
  $tb = New-Object System.Windows.Forms.TextBox
  $tb.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
  $tb.Font = $script:textFont
  $tb.Width = (S 230)
  $tb.BackColor = [System.Drawing.Color]::White
  $tb.ForeColor = $script:inkColor
  $h = [int]$tb.PreferredHeight
  $top = $y - [int]($h / 2)
  $script:textPoint = New-Object System.Drawing.Point($x, $top)
  $tb.Location = New-Object System.Drawing.Point($x, $top)
  $script:textBox = $tb
  $owner.Controls.Add($tb)
  $tb.Focus()
  $tb.Add_KeyDown({
    param($sender, $ev)
    if ($ev.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
      Commit-TextEditor $true
      $ev.SuppressKeyPress = $true
    } elseif ($ev.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
      Commit-TextEditor $false
      $ev.SuppressKeyPress = $true
    }
  })
  # Clicking elsewhere drops the box; keep whatever was typed.
  $tb.Add_LostFocus({ param($sender, $ev) if ($null -ne $script:textBox) { Commit-TextEditor $true } })
  $owner.Invalidate()
}

function Commit-TextEditor {
  param([bool]$keep)
  $tb = $script:textBox
  if ($null -eq $tb) { return }
  $script:textBox = $null
  $text = ''
  if ($keep) {
    $raw = $tb.Text
    if ($null -ne $raw) { $text = $raw.Trim() }
  }
  $pt = $script:textPoint
  if ($null -ne $script:form) {
    try { $script:form.Controls.Remove($tb) } catch { }
  }
  try { $tb.Dispose() } catch { }
  if ($text.Length -gt 0 -and $null -ne $script:inkG) {
    $stroke = @{ Kind = 'text'; Color = (Get-PenColor); Width = (Get-PenWidth); Text = $text; Point = $pt }
    [void]$script:strokes.Add($stroke)
    Draw-Stroke $script:inkG $stroke 0 0
  }
  if ($null -ne $script:form) { try { $script:form.Activate() } catch { }; $script:form.Invalidate() }
}

function Get-ButtonAt {
  param([int]$px, [int]$py)
  if ($script:phase -ne 'adjust') { return '' }
  if ($null -eq $script:measureG) { return '' }
  $layout = Get-ToolbarLayout $script:sel
  foreach ($name in $script:toolNames) {
    if ($layout['tools'][$name].Contains($px, $py)) { return 'tool:' + $name }
  }
  if ($layout['copy'].Contains($px, $py)) { return 'copy' }
  if ($layout['cancel'].Contains($px, $py)) { return 'cancel' }
  if ($layout['insert'].Contains($px, $py)) { return 'insert' }
  return ''
}

function Set-SelectionFromEdges {
  param([int]$left, [int]$top, [int]$right, [int]$bottom)
  if ($left -gt $right) { $t = $left; $left = $right; $right = $t }
  if ($top -gt $bottom) { $t = $top; $top = $bottom; $bottom = $t }
  if ($left -lt 0) { $left = 0 }
  if ($top -lt 0) { $top = 0 }
  if ($right -gt $script:vs.Width) { $right = $script:vs.Width }
  if ($bottom -gt $script:vs.Height) { $bottom = $script:vs.Height }
  $script:sel = New-Object System.Drawing.Rectangle($left, $top, ($right - $left), ($bottom - $top))
}

# --- Drawing primitives --------------------------------------------------
function Get-RoundRectPath {
  param($rect, [single]$radius)
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = [single]($radius * 2)
  if ($d -gt $rect.Width) { $d = [single]$rect.Width }
  if ($d -gt $rect.Height) { $d = [single]$rect.Height }
  $x = [single]$rect.X; $y = [single]$rect.Y
  $w = [single]$rect.Width; $h = [single]$rect.Height
  if ($d -le 2) {
    $path.AddRectangle((New-Object System.Drawing.RectangleF($x, $y, $w, $h)))
    return $path
  }
  $path.AddArc($x, $y, $d, $d, 180, 90)
  $path.AddArc(($x + $w - $d), $y, $d, $d, 270, 90)
  $path.AddArc(($x + $w - $d), ($y + $h - $d), $d, $d, 0, 90)
  $path.AddArc($x, ($y + $h - $d), $d, $d, 90, 90)
  $path.CloseFigure()
  return $path
}

function Fill-RoundedRect {
  param($gg, $rect, [single]$radius, $brush)
  $path = Get-RoundRectPath $rect $radius
  try { $gg.FillPath($brush, $path) } finally { $path.Dispose() }
}

# White card, hairline border, faint drop shadow. Used by the size chip and the
# toolbar so both read as the same surface family.
function Draw-Card {
  param($gg, $rect, [single]$radius)
  $sh = New-Object System.Drawing.Rectangle(($rect.X - (S 2)), ($rect.Y + (S 1)), ($rect.Width + (S 4)), ($rect.Height + (S 5)))
  Fill-RoundedRect $gg $sh ($radius + (S 2)) $script:shadowBrush
  Fill-RoundedRect $gg $rect $radius $script:whiteBrush
  $path = Get-RoundRectPath $rect $radius
  try { $gg.DrawPath($script:chipBorderPen, $path) } finally { $path.Dispose() }
}

function Draw-IconCopy {
  param($gg, [single]$x, [single]$y, [single]$s, $pen)
  $half = [single]($s * 0.6)
  $off = [single]($s * 0.4)
  # Two rounded sheets, the front one offset down-left.
  $back = New-Object System.Drawing.Rectangle([int]($x + $off), [int]$y, [int]$half, [int]$half)
  $front = New-Object System.Drawing.Rectangle([int]$x, [int]($y + $off), [int]$half, [int]$half)
  foreach ($r in @($back, $front)) {
    $path = Get-RoundRectPath $r 1.5
    try { $gg.DrawPath($pen, $path) } finally { $path.Dispose() }
  }
}

function Draw-IconCheck {
  param($gg, [single]$x, [single]$y, [single]$s, $pen)
  $pts = New-Object 'System.Drawing.PointF[]' 3
  $pts[0] = New-Object System.Drawing.PointF(($x + $s * 0.14), ($y + $s * 0.54))
  $pts[1] = New-Object System.Drawing.PointF(($x + $s * 0.4), ($y + $s * 0.8))
  $pts[2] = New-Object System.Drawing.PointF(($x + $s * 0.86), ($y + $s * 0.2))
  $gg.DrawLines($pen, $pts)
}

function Draw-IconX {
  param($gg, [single]$x, [single]$y, [single]$s, $pen)
  $gg.DrawLine($pen, ($x + $s * 0.2), ($y + $s * 0.2), ($x + $s * 0.8), ($y + $s * 0.8))
  $gg.DrawLine($pen, ($x + $s * 0.8), ($y + $s * 0.2), ($x + $s * 0.2), ($y + $s * 0.8))
}

# Icon plus label, centred as one group inside the item rect.
function Draw-ItemContent {
  param($gg, $rect, [string]$label, [string]$icon, $pen, $brush, $font)
  $iconSize = S 14
  $iconGap = S 6
  $ts = $gg.MeasureString($label, $font)
  $total = $iconSize + $iconGap + $ts.Width
  $ix = [single]($rect.X + ($rect.Width - $total) / 2)
  $iy = [single]($rect.Y + ($rect.Height - $iconSize) / 2)
  if ($icon -eq 'copy') { Draw-IconCopy $gg $ix $iy $iconSize $pen }
  elseif ($icon -eq 'check') { Draw-IconCheck $gg $ix $iy $iconSize $pen }
  elseif ($icon -eq 'x') { Draw-IconX $gg $ix $iy $iconSize $pen }
  $ty = [single]($rect.Y + ($rect.Height - $ts.Height) / 2)
  $gg.DrawString($label, $font, $brush, (New-Object System.Drawing.PointF(($ix + $iconSize + $iconGap), $ty)))
}

# --- Stroke replay -------------------------------------------------------
# Every stroke lives in screen coordinates; ox/oy shift it into the target
# surface (0,0 when painting the screen-sized layer, -sel.X,-sel.Y when
# compositing a crop).
function Draw-MosaicBlock {
  param($gg, $rect, [int]$ox, [int]$oy, [int]$block)
  if ($rect.Width -lt 2 -or $rect.Height -lt 2) { return }
  $cols = [Math]::Max(1, [int][Math]::Ceiling($rect.Width / $block))
  $rows = [Math]::Max(1, [int][Math]::Ceiling($rect.Height / $block))
  if ($cols -gt 400 -or $rows -gt 400) { return }
  $small = New-Object System.Drawing.Bitmap($cols, $rows)
  $sg = [System.Drawing.Graphics]::FromImage($small)
  try {
    $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
    $dest = New-Object System.Drawing.Rectangle(0, 0, $cols, $rows)
    $src = New-Object System.Drawing.Rectangle($rect.X, $rect.Y, $rect.Width, $rect.Height)
    $sg.DrawImage($script:bmp, $dest, $src, [System.Drawing.GraphicsUnit]::Pixel)
  } finally { $sg.Dispose() }
  try {
    $prev = $gg.InterpolationMode
    $gg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
    $outRect = New-Object System.Drawing.Rectangle(($rect.X - $ox), ($rect.Y - $oy), $rect.Width, $rect.Height)
    $gg.DrawImage($small, $outRect)
    $gg.InterpolationMode = $prev
  } finally { $small.Dispose() }
}

function Draw-Stroke {
  param($gg, $stroke, [int]$ox = 0, [int]$oy = 0)
  if ($null -eq $stroke) { return }
  if ($stroke.Kind -eq 'mosaic') {
    $block = (S 8)
    if ($stroke.ContainsKey('Block')) { $block = $stroke.Block }
    Draw-MosaicBlock $gg $stroke.Rect $ox $oy $block
    return
  }
  if ($stroke.Kind -eq 'number') {
    # A filled disc with the step number knocked out of it: solid enough to read
    # over any screenshot, and the digit flips to dark on a light fill.
    $p = $stroke.Point
    $rad = [single](S 12)
    $cx = [single]($p.X - $ox); $cy = [single]($p.Y - $oy)
    $brush = New-Object System.Drawing.SolidBrush($stroke.Color)
    try { $gg.FillEllipse($brush, ($cx - $rad), ($cy - $rad), ($rad * 2), ($rad * 2)) } finally { $brush.Dispose() }
    $lum = ($stroke.Color.R * 0.299) + ($stroke.Color.G * 0.587) + ($stroke.Color.B * 0.114)
    $tb = $script:whiteBrush
    if ($lum -ge 150) { $tb = $script:inkBrush }
    $box = New-Object System.Drawing.RectangleF(($cx - $rad), ($cy - $rad), ($rad * 2), ($rad * 2))
    $gg.DrawString([string]$stroke.Num, $script:numFont, $tb, $box, $script:centerFormat)
    return
  }
  if ($stroke.Kind -eq 'text') {
    # Outlined text: the glyph outline is widened into a separate white path and
    # filled first, then the ink on top. Four offset DrawString passes left the
    # strokes muddy at 16px, especially on CJK glyphs.
    if ([string]::IsNullOrWhiteSpace($stroke.Text)) { return }
    $p = $stroke.Point
    $x = [single]($p.X - $ox); $y = [single]($p.Y - $oy)
    $fam = New-Object System.Drawing.FontFamily('Microsoft YaHei UI')
    $fmt = New-Object System.Drawing.StringFormat([System.Drawing.StringFormat]::GenericTypographic)
    $fp = New-Object System.Drawing.Drawing2D.GraphicsPath
    $wide = $null
    $haloPen = $null
    try {
      # AddString sizes in points; the font is declared in pixels, so scale by 0.75.
      $fp.AddString($stroke.Text, $fam, [int][System.Drawing.FontStyle]::Regular, [single]($script:textFont.Size * 0.75), (New-Object System.Drawing.PointF($x, $y)), $fmt)
      $wide = $fp.Clone()
      $haloPen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, [single][Math]::Max(1.5, (S 2)))
      $wide.Widen($haloPen)
      $gg.FillPath($script:whiteBrush, $wide)
      $brush = New-Object System.Drawing.SolidBrush($stroke.Color)
      try { $gg.FillPath($brush, $fp) } finally { $brush.Dispose() }
    } finally {
      if ($null -ne $haloPen) { $haloPen.Dispose() }
      if ($null -ne $wide) { $wide.Dispose() }
      $fp.Dispose(); $fam.Dispose(); $fmt.Dispose()
    }
    return
  }
  $pen = New-Object System.Drawing.Pen($stroke.Color, [single]$stroke.Width)
  try {
    $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    if ($stroke.Kind -eq 'pen') {
      $pts = $stroke.Points
      if ($pts.Count -eq 1) {
        $brush = New-Object System.Drawing.SolidBrush($stroke.Color)
        try {
          $rad = [single]($stroke.Width / 2)
          $gg.FillEllipse($brush, [single]($pts[0].X - $ox - $rad), [single]($pts[0].Y - $oy - $rad), [single]$stroke.Width, [single]$stroke.Width)
        } finally { $brush.Dispose() }
        return
      }
      $arr = New-Object 'System.Drawing.PointF[]' $pts.Count
      for ($i = 0; $i -lt $pts.Count; $i++) {
        $arr[$i] = New-Object System.Drawing.PointF([single]($pts[$i].X - $ox), [single]($pts[$i].Y - $oy))
      }
      $gg.DrawLines($pen, $arr)
      return
    }
    if ($stroke.Kind -eq 'rect') {
      $r = $stroke.Rect
      $gg.DrawRectangle($pen, ($r.X - $ox), ($r.Y - $oy), $r.Width, $r.Height)
      return
    }
    if ($stroke.Kind -eq 'arrow') {
      $a = $stroke.Points[0]; $b = $stroke.Points[1]
      $x1 = [single]($a.X - $ox); $y1 = [single]($a.Y - $oy)
      $x2 = [single]($b.X - $ox); $y2 = [single]($b.Y - $oy)
      $gg.DrawLine($pen, $x1, $y1, $x2, $y2)
      $dx = $x2 - $x1; $dy = $y2 - $y1
      $len = [Math]::Sqrt(($dx * $dx) + ($dy * $dy))
      if ($len -gt 4) {
        $ux = $dx / $len; $uy = $dy / $len
        $head = [Math]::Min([single](S 16), [single]($len * 0.5))
        $ca = [Math]::Cos(0.45); $sa = [Math]::Sin(0.45)
        $h1x = $x2 - (($ux * $ca) - ($uy * $sa)) * $head
        $h1y = $y2 - (($uy * $ca) + ($ux * $sa)) * $head
        $h2x = $x2 - (($ux * $ca) + ($uy * $sa)) * $head
        $h2y = $y2 - (($uy * $ca) - ($ux * $sa)) * $head
        $gg.DrawLine($pen, $x2, $y2, $h1x, $h1y)
        $gg.DrawLine($pen, $x2, $y2, $h2x, $h2y)
      }
    }
  } finally { $pen.Dispose() }
}

# Icon glyphs for the tool half of the bar, drawn in the same 1.4px ink stroke
# as the copy / cancel / insert icons so the strip reads as one family.
function Draw-ToolIcon {
  param($gg, $rect, [string]$kind)
  $s = [single](S 16)
  $x = [single]($rect.X + (($rect.Width - $s) / 2))
  $y = [single]($rect.Y + (($rect.Height - $s) / 2))
  $pen = $script:iconPen

  if ($kind -eq 'pen') {
    # Pencil: a slim barrel outline and a pointed tip, drawn as two polygons
    # that share the tip edge so the two halves read as one object.
    $body = New-Object 'System.Drawing.PointF[]' 4
    $body[0] = New-Object System.Drawing.PointF(($x + $s * 0.74), ($y + $s * 0.1))
    $body[1] = New-Object System.Drawing.PointF(($x + $s * 0.9), ($y + $s * 0.26))
    $body[2] = New-Object System.Drawing.PointF(($x + $s * 0.4), ($y + $s * 0.76))
    $body[3] = New-Object System.Drawing.PointF(($x + $s * 0.24), ($y + $s * 0.6))
    $gg.DrawPolygon($pen, $body)
    $tip = New-Object 'System.Drawing.PointF[]' 3
    $tip[0] = New-Object System.Drawing.PointF(($x + $s * 0.24), ($y + $s * 0.6))
    $tip[1] = New-Object System.Drawing.PointF(($x + $s * 0.4), ($y + $s * 0.76))
    $tip[2] = New-Object System.Drawing.PointF(($x + $s * 0.12), ($y + $s * 0.88))
    $gg.DrawPolygon($pen, $tip)
    return
  }
  if ($kind -eq 'rect') {
    $gg.DrawRectangle($pen, [single]($x + $s * 0.14), [single]($y + $s * 0.24), [single]($s * 0.72), [single]($s * 0.52))
    return
  }
  if ($kind -eq 'arrow') {
    $x1 = [single]($x + $s * 0.14); $y1 = [single]($y + $s * 0.8)
    $x2 = [single]($x + $s * 0.84); $y2 = [single]($y + $s * 0.2)
    $gg.DrawLine($pen, $x1, $y1, $x2, $y2)
    $gg.DrawLine($pen, $x2, $y2, [single]($x2 - $s * 0.3), [single]($y2 + $s * 0.12))
    $gg.DrawLine($pen, $x2, $y2, [single]($x2 - $s * 0.06), [single]($y2 + $s * 0.3))
    return
  }
  if ($kind -eq 'number') {
    # A ring with a line-drawn "1" inside: reads as "step badge" at 16px without
    # needing a filled glyph that would fight the 1.4px stroke family.
    $gg.DrawEllipse($pen, [single]($x + $s * 0.15), [single]($y + $s * 0.15), [single]($s * 0.7), [single]($s * 0.7))
    $mid = [single]($x + $s * 0.5)
    $gg.DrawLine($pen, $mid, [single]($y + $s * 0.3), $mid, [single]($y + $s * 0.72))
    $gg.DrawLine($pen, [single]($mid - $s * 0.09), [single]($y + $s * 0.37), $mid, [single]($y + $s * 0.3))
    $gg.DrawLine($pen, [single]($mid - $s * 0.07), [single]($y + $s * 0.72), [single]($mid + $s * 0.07), [single]($y + $s * 0.72))
    return
  }
  if ($kind -eq 'text') {
    # A capital T: crossbar plus stem, in the same stroke weight as the others.
    $gg.DrawLine($pen, [single]($x + $s * 0.16), [single]($y + $s * 0.22), [single]($x + $s * 0.84), [single]($y + $s * 0.22))
    $gg.DrawLine($pen, [single]($x + $s * 0.5), [single]($y + $s * 0.22), [single]($x + $s * 0.5), [single]($y + $s * 0.8))
    return
  }
  if ($kind -eq 'mosaic') {
    # Two-by-two blocks packed tight with a hairline gutter, so the glyph reads
    # as one patch broken into pixels rather than four loose squares.
    $d = [single]($s * 0.34)
    $g = [single]($s * 0.06)
    $span = ($d * 2) + $g
    $x0 = [single]($x + (($s - $span) / 2))
    $y0 = [single]($y + (($s - $span) / 2))
    $brush = New-Object System.Drawing.SolidBrush($script:inkColor)
    try {
      $gg.FillRectangle($brush, $x0, $y0, $d, $d)
      $gg.FillRectangle($brush, [single]($x0 + $d + $g), $y0, $d, $d)
      $gg.FillRectangle($brush, $x0, [single]($y0 + $d + $g), $d, $d)
      $gg.FillRectangle($brush, [single]($x0 + $d + $g), [single]($y0 + $d + $g), $d, $d)
    } finally { $brush.Dispose() }
    return
  }
  if ($kind -eq 'undo') {
    # An open arc sweeping up from the left, with a small head at its tail.
    $arcR = [single]($s * 0.3)
    $arcL = [single]($x + $s * 0.2)
    $arcT = [single]($y + $s * 0.24)
    $gg.DrawArc($pen, $arcL, $arcT, [single]($arcR * 2), [single]($arcR * 2), 180, 200)
    $tailX = $arcL
    $tailY = [single]($arcT + $arcR)
    $gg.DrawLine($pen, $tailX, $tailY, [single]($tailX + $s * 0.14), [single]($tailY - $s * 0.1))
    $gg.DrawLine($pen, $tailX, $tailY, [single]($tailX + $s * 0.16), [single]($tailY + $s * 0.04))
    return
  }
  if ($kind -eq 'color') {
    $c = Get-PenColor
    $brush = New-Object System.Drawing.SolidBrush($c)
    try {
      $gg.FillEllipse($brush, [single]($x + $s * 0.1), [single]($y + $s * 0.1), [single]($s * 0.8), [single]($s * 0.8))
    } finally { $brush.Dispose() }
    $gg.DrawEllipse($script:handlePen, [single]($x + $s * 0.1), [single]($y + $s * 0.1), [single]($s * 0.8), [single]($s * 0.8))
    return
  }
}

# Live stroke while the pointer is down: same painter, drawn straight onto the
# overlay so the layer never has to be repainted mid-drag.
function Draw-LiveStroke {
  param($gg)
  if (-not $script:drawing) { return }
  $kind = $script:tool
  $stroke = $null
  if ($kind -eq 'pen') {
    if ($script:drawPoints.Count -eq 0) { return }
    $stroke = @{ Kind = 'pen'; Color = (Get-PenColor); Width = (Get-PenWidth); Points = $script:drawPoints }
  } elseif ($kind -eq 'arrow') {
    $pts = New-Object System.Collections.ArrayList
    [void]$pts.Add($script:drawStart)
    [void]$pts.Add($script:drawEnd)
    $stroke = @{ Kind = 'arrow'; Color = (Get-PenColor); Width = (Get-PenWidth); Points = $pts }
  } elseif ($kind -eq 'mosaic') {
    $r = Get-DragRect $script:drawStart $script:drawEnd
    if ($r.Width -lt 2 -or $r.Height -lt 2) { return }
    # Preview only: the pixels get sampled once, on release.
    $pen = New-Object System.Drawing.Pen($script:inkColor, 1)
    try {
      $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
      $gg.DrawRectangle($pen, $r.X, $r.Y, $r.Width, $r.Height)
    } finally { $pen.Dispose() }
    return
  } else {
    $r = Get-DragRect $script:drawStart $script:drawEnd
    if ($r.Width -lt 2 -or $r.Height -lt 2) { return }
    $stroke = @{ Kind = 'rect'; Color = (Get-PenColor); Width = (Get-PenWidth); Rect = $r }
  }
  Draw-Stroke $gg $stroke 0 0
}

function Get-DragRect {
  param($a, $b)
  $l = [Math]::Min($a.X, $b.X)
  $t = [Math]::Min($a.Y, $b.Y)
  $r = [Math]::Max($a.X, $b.X)
  $bo = [Math]::Max($a.Y, $b.Y)
  return (New-Object System.Drawing.Rectangle($l, $t, ($r - $l), ($bo - $t)))
}

# Commit the live stroke: append it to the replay list and ink it once, so the
# per-frame paint keeps blitting a finished layer instead of re-walking paths.
function Finish-Stroke {
  param([int]$x, [int]$y)
  $color = Get-PenColor
  $width = Get-PenWidth
  $stroke = $null
  if ($script:tool -eq 'pen') {
    if ($script:drawPoints.Count -eq 0) { return }
    $stroke = @{ Kind = 'pen'; Color = $color; Width = $width; Points = $script:drawPoints }
    # New list, not Clear: the stroke keeps the points it was built with.
    $script:drawPoints = New-Object System.Collections.ArrayList
  } elseif ($script:tool -eq 'arrow') {
    $end = New-Object System.Drawing.Point($x, $y)
    if ([Math]::Abs($end.X - $script:drawStart.X) -lt 3 -and [Math]::Abs($end.Y - $script:drawStart.Y) -lt 3) { return }
    $pts = New-Object System.Collections.ArrayList
    [void]$pts.Add($script:drawStart)
    [void]$pts.Add($end)
    $stroke = @{ Kind = 'arrow'; Color = $color; Width = $width; Points = $pts }
  } elseif ($script:tool -eq 'mosaic') {
    $r = Get-DragRect $script:drawStart (New-Object System.Drawing.Point($x, $y))
    if ($r.Width -lt 6 -or $r.Height -lt 6) { return }
    $stroke = @{ Kind = 'mosaic'; Color = $color; Width = $width; Rect = $r; Block = (Get-MosaicBlock) }
  } else {
    $r = Get-DragRect $script:drawStart (New-Object System.Drawing.Point($x, $y))
    if ($r.Width -lt 3 -or $r.Height -lt 3) { return }
    $stroke = @{ Kind = 'rect'; Color = $color; Width = $width; Rect = $r }
  }
  if ($null -eq $stroke -or $null -eq $script:inkG) { return }
  [void]$script:strokes.Add($stroke)
  Draw-Stroke $script:inkG $stroke 0 0
}

function Rebuild-Ink {
  if ($null -eq $script:inkG) { return }
  $script:inkG.Clear([System.Drawing.Color]::Transparent)
  foreach ($stroke in $script:strokes) { Draw-Stroke $script:inkG $stroke 0 0 }
  if ($null -ne $script:form) { $script:form.Invalidate() }
}

# White rounded size chip ("640 * 480") just outside the top-left corner.
function Draw-SizeChip {
  param($gg, $r)
  $label = ('{0} * {1}' -f $r.Width, $r.Height)
  $ts = $gg.MeasureString($label, $script:chipFont)
  $padX = S 10; $padY = S 6
  $w = [int][Math]::Ceiling($ts.Width + $padX * 2)
  $h = [int][Math]::Ceiling($ts.Height + $padY * 2)
  $x = $r.X
  $offset = S 5
  $margin = S 4
  $y = $r.Y - $h - $offset
  # Flip inside the selection when the region is flush with the top edge, then
  # clamp again: a maximised window reports a small negative Y.
  if ($y -lt $margin) { $y = $r.Y + $offset }
  if ($y -lt $margin) { $y = $margin }
  if (($x + $w) -gt ($script:vs.Width - $margin)) { $x = $script:vs.Width - $margin - $w }
  if ($x -lt $margin) { $x = $margin }
  $rect = New-Object System.Drawing.Rectangle($x, $y, $w, $h)
  Draw-Card $gg $rect (S 8)
  $tf = New-Object System.Drawing.RectangleF(($x + $padX), ($y + $padY), ($w - $padX * 2), ($h - $padY * 2))
  $gg.DrawString($label, $script:chipFont, $script:inkBrush, $tf, $script:centerFormat)
}

# Eight white round handles on the corners and edge midpoints.
function Draw-Handles {
  param($gg, $r)
  $points = Get-HandlePoints $r
  $d = S 8
  $rad = $d / 2
  foreach ($key in $points.Keys) {
    $p = $points[$key]
    $gg.FillEllipse($script:handleBrush, ($p[0] - $rad), ($p[1] - $rad), $d, $d)
    $gg.DrawEllipse($script:handlePen, ($p[0] - $rad), ($p[1] - $rad), $d, $d)
  }
}

function Draw-Toolbar {
  param($gg, $r)
  $layout = Get-ToolbarLayout $r
  Draw-Card $gg $layout['bar'] (S 10)

  $tools = $layout['tools']
  foreach ($name in $script:toolNames) {
    $it = $tools[$name]
    $inset = New-Object System.Drawing.Rectangle(($it.X + (S 2)), ($it.Y + (S 2)), ($it.Width - (S 4)), ($it.Height - (S 4)))
    if ($name -eq $script:tool) {
      Fill-RoundedRect $gg $inset (S 6) $script:toolActiveBrush
    } elseif ($script:hoverButton -eq ('tool:' + $name)) {
      Fill-RoundedRect $gg $inset (S 6) $script:hoverBrush
    }
    Draw-ToolIcon $gg $it $name
  }

  foreach ($key in @('copy', 'cancel', 'insert')) {
    if ($script:hoverButton -eq $key) {
      $it = $layout[$key]
      $hv = New-Object System.Drawing.Rectangle(($it.X + (S 2)), ($it.Y + (S 5)), ($it.Width - (S 4)), ($it.Height - (S 10)))
      Fill-RoundedRect $gg $hv (S 6) $script:hoverBrush
    }
  }

  $copyLabel = $script:labelCopy
  if ($script:copiedAt -gt 0) {
    $age = [Environment]::TickCount - $script:copiedAt
    if ($age -ge 0 -and $age -lt 1500) { $copyLabel = $script:labelCopied }
  }
  Draw-ItemContent $gg $layout['copy'] $copyLabel 'copy' $script:iconPen $script:inkBrush $script:labelFont
  Draw-ItemContent $gg $layout['cancel'] $script:labelCancel 'x' $script:iconPen $script:inkBrush $script:labelFont

  foreach ($dvKey in @('divider', 'divider2')) {
    $dv = $layout[$dvKey]
    $gg.DrawLine($script:dividerPen, ($dv.X + 0.5), $dv.Y, ($dv.X + 0.5), ($dv.Y + $dv.Height))
  }

  Draw-ItemContent $gg $layout['insert'] $script:labelInsert 'check' $script:iconPen $script:inkBrush $script:labelFont

  if ($script:hoverButton.StartsWith('tool:')) {
    $hoverKey = $script:hoverButton.Substring(5)
    if ($script:toolLabels.ContainsKey($hoverKey)) {
      Draw-ToolTip $gg $tools[$hoverKey] (Get-ToolLabel $hoverKey)
    }
  }
}

# Crop the frozen frame and lay every stroke on top in one blit: the layer is
# already screen-aligned, so the marks land exactly where they were painted.
function Compose-Crop {
  param($rect)
  $crop = $script:bmp.Clone($rect, $script:bmp.PixelFormat)
  if ($null -eq $script:inkBmp -or $script:strokes.Count -eq 0) { return $crop }
  try {
    $cg = [System.Drawing.Graphics]::FromImage($crop)
    try {
      $cg.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceOver
      $dest = New-Object System.Drawing.Rectangle(0, 0, $crop.Width, $crop.Height)
      $cg.DrawImage($script:inkBmp, $dest, $rect.X, $rect.Y, $rect.Width, $rect.Height, [System.Drawing.GraphicsUnit]::Pixel)
    } finally { $cg.Dispose() }
    return $crop
  } catch {
    return $crop
  }
}

function Copy-SelectionToClipboard {
  $sel = $script:sel
  if ($sel.Width -lt 1 -or $sel.Height -lt 1) { return }
  $crop = $null
  try {
    $crop = Compose-Crop $sel
    [System.Windows.Forms.Clipboard]::SetImage($crop)
  } catch {
  } finally {
    if ($null -ne $crop) { $crop.Dispose() }
  }
}

function Save-Crop {
  param($rect, [string]$OutDir)
  $crop = $null
  try {
    $crop = Compose-Crop $rect
    # Milliseconds keep back-to-back captures from overwriting each other.
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $file = Join-Path $OutDir ('shot-' + $stamp + '.png')
    $crop.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    try { [System.Windows.Forms.Clipboard]::SetImage($crop) } catch { }
    return $file
  } finally {
    if ($null -ne $crop) { $crop.Dispose() }
  }
}

# One full gesture: grab the frame, run the overlay, return what happened.
# Called once per click in -Serve mode and once per process otherwise.
function Invoke-OneCapture {
  param(
    [string]$OutDir = '',
    [int]$TimeoutSeconds = 120,
    [bool]$FullScreen = $false,
    [int]$DelaySeconds = 0
  )

  # Menus, tooltips and hover panels close as soon as the button is pressed
  # outside them, so a delayed grab is the only way to catch them.
  if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }

  if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $env:TEMP 'dsh-screenshots'
  }
  if (-not (Test-Path -LiteralPath $OutDir)) {
    try {
      New-Item -ItemType Directory -Path $OutDir -Force -ErrorAction Stop | Out-Null
    } catch {
      $OutDir = Join-Path $env:TEMP ('dsh-shot-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
      New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
  }

  # Release the previous frame first: at 4480x1600 each full-desktop bitmap is
  # ~28MB, and holding two of them between clicks costs more than rebuilding.
  if ($null -ne $script:measureG) { try { $script:measureG.Dispose() } catch { } }
  if ($null -ne $script:bmp) { try { $script:bmp.Dispose() } catch { } }
  $script:measureG = $null
  $script:bmp = $null

  # Out of the frame first, then grab.
  Hide-HostWindow

  $script:vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $script:bmp = New-Object System.Drawing.Bitmap($script:vs.Width, $script:vs.Height)
  $g = [System.Drawing.Graphics]::FromImage($script:bmp)
  $g.CopyFromScreen($script:vs.X, $script:vs.Y, 0, 0, (New-Object System.Drawing.Size($script:vs.Width, $script:vs.Height)))
  $g.Dispose()

  # One measuring context shared by layout and painting, so the toolbar's hit
  # rects are exactly the rects that were drawn.
  $script:measureG = [System.Drawing.Graphics]::FromImage($script:bmp)

  if ($FullScreen) {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $sel = New-Object System.Drawing.Rectangle(($b.X - $script:vs.X), ($b.Y - $script:vs.Y), $b.Width, $b.Height)
    $file = Save-Crop $sel $OutDir
    Restore-HostWindow
    return @{ Status = 'OK'; Path = $file }
  }

  Reset-GestureState
  Reset-Annotation
  $script:tick = 0
  $script:copiedAt = 0
  $script:timeout = $TimeoutSeconds

  $form = New-Object System.Windows.Forms.Form
  $script:form = $form
  $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
  $form.Bounds = New-Object System.Drawing.Rectangle($script:vs.X, $script:vs.Y, $script:vs.Width, $script:vs.Height)
  # Under per-monitor DPI awareness WinForms would re-scale the form when it spans
  # displays with different factors; every coordinate here is already a physical
  # pixel, so layout scaling must stay out of the way.
  $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
  $form.TopMost = $true
  $form.ShowInTaskbar = $false
  $form.Cursor = [System.Windows.Forms.Cursors]::Cross
  $form.KeyPreview = $true
  $form.BackColor = [System.Drawing.Color]::Black
  $form.Text = 'DSH Screen Capture'

  # DoubleBuffered and SetStyle are protected members, so plain property assignment
  # silently fails and the overlay flickers. Reach them through reflection instead.
  try {
    $flags = [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic
    [System.Windows.Forms.Form].GetProperty('DoubleBuffered', $flags).SetValue($form, $true, $null)
    $style = [System.Windows.Forms.ControlStyles]::AllPaintingInWmPaint -bor `
      [System.Windows.Forms.ControlStyles]::OptimizedDoubleBuffer -bor `
      [System.Windows.Forms.ControlStyles]::UserPaint
    [System.Windows.Forms.Control].GetMethod('SetStyle', $flags).Invoke($form, @($style, $true)) | Out-Null
  } catch { }

  # Force the handle into existence so the probe can exclude it.
  $script:overlayHwnd = $form.Handle

  # The chrome is authored in logical pixels; read the physical factor off the
  # overlay's own device context (WinForms' DeviceDpi reports 96 here under
  # per-monitor v2, Graphics.DpiX is the real 144).
  try {
    $probe = [System.Drawing.Graphics]::FromHwnd($script:overlayHwnd)
    $factor = [double]$probe.DpiX / 96.0
    $probe.Dispose()
    Set-UiScale $factor
  } catch {
    Set-UiScale 1
  }

  # Rebuild the target list per capture: windows open and close between clicks.
  # EnumWindows returns them topmost-first (z-order); after filtering shell / tool
  # / transparent / title-less windows, the first entry containing the cursor wins.
  $script:windows = New-Object System.Collections.ArrayList
  [void][DshWin]::EnumWindows($script:enumProc, [IntPtr]::Zero)

  $form.Add_Paint({
    param($s, $e)
    $gg = $e.Graphics
    $gg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gg.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit

    # Blit the frozen desktop, knock the whole surface back, then restore the
    # selected region from the same bitmap. One fill plus a clipped blit: laying
    # four rectangles around the hole instead leaves a faint seam row on the
    # shared edges, which reads as two white lines across the screen.
    $gg.DrawImageUnscaled($script:bmp, 0, 0)

    $sel = $script:sel
    $vw = $script:vs.Width
    $vh = $script:vs.Height

    $gg.FillRectangle($script:dimBrush, 0, 0, $vw, $vh)

    if ($sel.Width -gt 1 -and $sel.Height -gt 1) {
      $gg.SetClip($sel)
      $gg.DrawImageUnscaled($script:bmp, 0, 0)
      # Marks ride on their own layer, clipped to the region exactly like the
      # region itself: whatever sticks out of it is what the crop will drop.
      if ($null -ne $script:inkBmp) { $gg.DrawImageUnscaled($script:inkBmp, 0, 0) }
      Draw-LiveStroke $gg
      $gg.ResetClip()

      # The half-pixel offset keeps a 1px dash crisp instead of blurred across
      # two rows of pixels.
      $gg.DrawRectangle($script:accentPen, ($sel.X - 0.5), ($sel.Y - 0.5), ($sel.Width + 1), ($sel.Height + 1))
      Draw-SizeChip $gg $sel
      # Adjust mode: eight handles plus the action bar, so the region can be
      # nudged and resized before it becomes an attachment.
      if ($script:phase -eq 'adjust') {
        Draw-Handles $gg $sel
        Draw-Toolbar $gg $sel
      }
      return
    }
  })

  $form.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
      # Right-click on a tool cycles its setting instead of leaving the capture:
      # one button per tool still covers fine / medium / coarse.
      if ($script:phase -eq 'adjust') {
        $rButton = Get-ButtonAt $e.X $e.Y
        if ($rButton -eq 'tool:pen') {
          $script:penWidthIndex = ($script:penWidthIndex + 1) % $script:penWidths.Count
          $script:hoverButton = $rButton
          $s.Invalidate()
          return
        }
        if ($rButton -eq 'tool:mosaic') {
          $script:mosaicIndex = ($script:mosaicIndex + 1) % $script:mosaicBlocks.Count
          $script:hoverButton = $rButton
          $s.Invalidate()
          return
        }
      }
      $script:committed = $false
      $s.Close()
      return
    }
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }

    # Adjust mode owns every press: handles and body resize/move the same
    # selection instead of starting a new one, and the confirm bar acts on press.
    if ($script:phase -eq 'adjust') {
      $button = Get-ButtonAt $e.X $e.Y
      if ($button -eq 'insert') { $script:committed = $true; Activate-HostWindow; $s.Close(); return }
      if ($button -eq 'cancel') { $script:committed = $false; $s.Close(); return }
      if ($button -eq 'copy') {
        # Copy without closing: the region stays editable, and confirming still
        # sends it to the conversation.
        Copy-SelectionToClipboard
        $script:copiedAt = [Environment]::TickCount
        $s.Invalidate()
        return
      }
      if ($button.StartsWith('tool:')) {
        $toolKey = $button.Substring(5)
        # Switching tools commits an open text box instead of stranding it.
        if ($null -ne $script:textBox) { Commit-TextEditor $true }
        if ($toolKey -eq 'undo') {
          if ($script:strokes.Count -gt 0) {
            $script:strokes.RemoveAt($script:strokes.Count - 1)
            Rebuild-Ink
          }
          return
        }
        if ($toolKey -eq 'color') {
          $script:penColorIndex = ($script:penColorIndex + 1) % $script:penColors.Count
          $s.Invalidate()
          return
        }
        # Picking the active tool again hands the body drag back to the region.
        if ($script:tool -eq $toolKey) { $script:tool = 'move' } else { $script:tool = $toolKey }
        $s.Invalidate()
        return
      }
      # A step badge drops on the click point: numbering takes no drag, so it
      # commits immediately and the counter moves on.
      if ($script:tool -eq 'number' -and $script:sel.Contains($e.X, $e.Y)) {
        $stroke = @{ Kind = 'number'; Color = (Get-PenColor); Width = (Get-PenWidth); Point = (New-Object System.Drawing.Point($e.X, $e.Y)); Num = $script:numberNext }
        $script:numberNext++
        if ($null -ne $script:inkG) {
          [void]$script:strokes.Add($stroke)
          Draw-Stroke $script:inkG $stroke 0 0
        }
        $s.Invalidate()
        return
      }
      if ($script:tool -eq 'text' -and $script:sel.Contains($e.X, $e.Y)) {
        Show-TextEditor $s $e.X $e.Y
        return
      }
      # A drawing tool owns the body: press starts a stroke instead of a move.
      if ($script:tool -ne 'move' -and $script:sel.Contains($e.X, $e.Y)) {
        $script:drawing = $true
        $script:drawStart = New-Object System.Drawing.Point($e.X, $e.Y)
        $script:drawEnd = New-Object System.Drawing.Point($e.X, $e.Y)
        $script:drawPoints = New-Object System.Collections.ArrayList
        if ($script:tool -eq 'pen') { [void]$script:drawPoints.Add($script:drawStart) }
        $s.Invalidate()
        return
      }
      # Once marks exist the region freezes: strokes stay in screen coordinates,
      # so moving or resizing the crop underneath them would decouple the marks
      # from what gets saved. Undo them away to edit the region again.
      if ($script:strokes.Count -gt 0) { return }
      $handle = Get-HandleAt $e.X $e.Y
      if ($handle -ne '') {
        $script:adjustMode = 'resize'
        $script:resizeEdge = $handle
        $script:resizeStart = New-Object System.Drawing.Point($e.X, $e.Y)
        $script:resizeStartRect = $script:sel
        return
      }
      if ($script:sel.Contains($e.X, $e.Y)) {
        $script:adjustMode = 'move'
        $script:moveStart = New-Object System.Drawing.Point($e.X, $e.Y)
        $script:moveStartRect = $script:sel
        return
      }
      # A press outside the selection starts over.
    }

    # A press only records intent. Committing here would steal every drag that
    # starts inside a window - which is most of the screen - so a manual region
    # could never be drawn over an application. Release decides instead.
    $script:phase = 'selecting'
    $script:origin = New-Object System.Drawing.Point($e.X, $e.Y)
    $script:downWindow = Resolve-Window $e.X $e.Y
    $script:dragged = $false
    $script:pressed = $true
    $script:hoverButton = ''
    if ($null -ne $script:downWindow) {
      Set-WindowSelection $script:downWindow
    } else {
      $script:sel = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
      $script:mode = 'none'
      $script:hoverTitle = ''
    }
    $s.Invalidate()
  })

  $form.Add_MouseMove({
    param($s, $e)
    if ($script:drawing) {
      $p = New-Object System.Drawing.Point($e.X, $e.Y)
      if ($script:tool -eq 'pen') {
        if ($script:drawPoints.Count -eq 0) {
          [void]$script:drawPoints.Add($p)
        } else {
          $last = $script:drawPoints[$script:drawPoints.Count - 1]
          # Thinning by 2px: the paint pass replays the whole path every frame,
          # so a redundant point costs a segment for no visible gain.
          if ([Math]::Abs($p.X - $last.X) -ge 2 -or [Math]::Abs($p.Y - $last.Y) -ge 2) {
            [void]$script:drawPoints.Add($p)
          }
        }
      } else {
        $script:drawEnd = $p
      }
      $s.Invalidate()
      return
    }
    if ($script:adjustMode -eq 'resize') {
      $r = $script:resizeStartRect
      $dx = $e.X - $script:resizeStart.X
      $dy = $e.Y - $script:resizeStart.Y
      $l = $r.X; $t = $r.Y; $rt = $r.Right; $bt = $r.Bottom
      if ($script:resizeEdge -match 'w') { $l += $dx }
      if ($script:resizeEdge -match 'e') { $rt += $dx }
      if ($script:resizeEdge -match 'n') { $t += $dy }
      if ($script:resizeEdge -match 's') { $bt += $dy }
      Set-SelectionFromEdges $l $t $rt $bt
      $s.Invalidate()
      return
    }
    if ($script:adjustMode -eq 'move') {
      $r = $script:moveStartRect
      $dx = $e.X - $script:moveStart.X
      $dy = $e.Y - $script:moveStart.Y
      $l = $r.X + $dx; $t = $r.Y + $dy
      $rt = $l + $r.Width; $bt = $t + $r.Height
      # Clamp by shifting the whole rect so the size survives hitting an edge.
      if ($l -lt 0) { $l = 0; $rt = $r.Width }
      if ($t -lt 0) { $t = 0; $bt = $r.Height }
      if ($rt -gt $script:vs.Width) { $rt = $script:vs.Width; $l = $rt - $r.Width }
      if ($bt -gt $script:vs.Height) { $bt = $script:vs.Height; $t = $bt - $r.Height }
      $script:sel = New-Object System.Drawing.Rectangle($l, $t, $r.Width, $r.Height)
      $s.Invalidate()
      return
    }

    if ($script:pressed) {
      # Movement inside the click tolerance keeps the window highlight, so a
      # slightly shaky click still selects the window instead of a 3px sliver.
      if (-not $script:dragged) {
        if ([Math]::Abs($e.X - $script:origin.X) -lt 4 -and [Math]::Abs($e.Y - $script:origin.Y) -lt 4) {
          return
        }
        $script:dragged = $true
        $script:hoverTitle = ''
      }
      $x1 = $script:origin.X; $x2 = $e.X
      if ($x1 -gt $x2) { $t = $x1; $x1 = $x2; $x2 = $t }
      $y1 = $script:origin.Y; $y2 = $e.Y
      if ($y1 -gt $y2) { $t = $y1; $y1 = $y2; $y2 = $t }
      $script:sel = New-Object System.Drawing.Rectangle($x1, $y1, ($x2 - $x1), ($y2 - $y1))
      $script:mode = 'drag'
      $s.Invalidate()
      return
    }

    if ($script:phase -eq 'adjust') {
      # Cursor feedback is what makes the handles discoverable.
      $handle = Get-HandleAt $e.X $e.Y
      $button = Get-ButtonAt $e.X $e.Y
      if ($handle -eq 'nw' -or $handle -eq 'se') {
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeNWSE
      } elseif ($handle -eq 'ne' -or $handle -eq 'sw') {
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeNESW
      } elseif ($handle -eq 'n' -or $handle -eq 's') {
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeNS
      } elseif ($handle -eq 'e' -or $handle -eq 'w') {
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeWE
      } elseif ($button -ne '') {
        $s.Cursor = [System.Windows.Forms.Cursors]::Hand
      } elseif ($script:tool -ne 'move' -and $script:sel.Contains($e.X, $e.Y)) {
        # A drawing tool owns the body, so the body stops advertising "move".
        $s.Cursor = [System.Windows.Forms.Cursors]::Cross
      } elseif ($script:sel.Contains($e.X, $e.Y)) {
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeAll
      } else {
        $s.Cursor = [System.Windows.Forms.Cursors]::Cross
      }
      if ($button -ne $script:hoverButton) {
        $script:hoverButton = $button
        $s.Invalidate()
      }
      return
    }

    $w = Resolve-Window $e.X $e.Y
    if ($null -ne $w) {
      Set-WindowSelection $w
    } else {
      $script:sel = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
      $script:mode = 'none'
      $script:hoverTitle = ''
    }
    $s.Invalidate()
  })

  $form.Add_MouseUp({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($script:drawing) {
      $script:drawing = $false
      Finish-Stroke $e.X $e.Y
      $s.Invalidate()
      return
    }
    if ($script:adjustMode -ne '') {
      $script:adjustMode = ''
      $s.Invalidate()
      return
    }
    if (-not $script:pressed) { return }
    $script:pressed = $false
    $wasDragged = $script:dragged
    $pressedWindow = $script:downWindow
    if ($wasDragged) {
      # Recompute from the release point: the last MouseMove can lag one message
      # behind the cursor, which would shave a few pixels off the region.
      $x1 = $script:origin.X; $x2 = $e.X
      if ($x1 -gt $x2) { $t = $x1; $x1 = $x2; $x2 = $t }
      $y1 = $script:origin.Y; $y2 = $e.Y
      if ($y1 -gt $y2) { $t = $y1; $y1 = $y2; $y2 = $t }
      $script:sel = New-Object System.Drawing.Rectangle($x1, $y1, ($x2 - $x1), ($y2 - $y1))
      # A real drag under 8px is a slip, not a region.
      if ($script:sel.Width -ge 8 -and $script:sel.Height -ge 8) {
        $script:phase = 'adjust'
        $script:mode = 'drag'
        $s.Cursor = [System.Windows.Forms.Cursors]::SizeAll
      } else {
        $script:phase = 'idle'
        $script:sel = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
        $script:mode = 'none'
        $script:hoverTitle = ''
      }
      $s.Invalidate()
      return
    }
    # No movement: the window under the cursor becomes the selection, still
    # editable, so a clicked window can be trimmed before confirming.
    if ($null -ne $pressedWindow) {
      Set-WindowSelection $pressedWindow
      $script:phase = 'adjust'
    } else {
      $script:phase = 'idle'
      $script:sel = New-Object System.Drawing.Rectangle(0, 0, 0, 0)
      $script:mode = 'none'
      $script:hoverTitle = ''
    }
    $s.Invalidate()
  })

  # Double-click inside the selection is the fast confirm path.
  $form.Add_DoubleClick({
    param($s, $e)
    # With a drawing tool the second click is part of a stroke, not a confirm.
    if ($script:phase -eq 'adjust' -and $script:tool -eq 'move' -and $script:sel.Contains($e.X, $e.Y)) {
      $script:committed = $true
      Activate-HostWindow
      $s.Close()
    }
  })

  $form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
      $script:committed = $false
      $s.Close()
      return
    }
    if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::Z) {
      if ($script:strokes.Count -gt 0) {
        $script:strokes.RemoveAt($script:strokes.Count - 1)
        Rebuild-Ink
      }
      return
    }
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter -and $script:phase -eq 'adjust') {
      $script:committed = $true
      Activate-HostWindow
      $s.Close()
    }
  })

  $timer = New-Object System.Windows.Forms.Timer
  $timer.Interval = 1000
  $timer.Add_Tick({
    $script:tick++
    # An overlay left behind by a dead host would cover the desktop with a
    # topmost form that no one can dismiss.
    if (-not (Test-ParentAlive)) {
      $script:committed = $false
      $script:form.Close()
      return
    }
    if ($script:tick -ge $script:timeout) { $script:form.Close() }
    # Repaint while the "已复制" acknowledgement is still on screen, so the label
    # reverts to "复制" even if the mouse never moves again.
    if ($script:copiedAt -gt 0) {
      $age = [Environment]::TickCount - $script:copiedAt
      if ($age -ge 0 -and $age -lt 2000) { $script:form.Invalidate() }
    }
  })
  $timer.Start()

  $form.Add_Shown({
    param($s, $e)
    $s.Activate()
    $s.BringToFront()
  })

  try {
    if ($script:serveMode -and $null -ne $script:gestureWatch) {
      [Console]::Out.WriteLine('SHOWN|' + $script:gestureWatch.ElapsedMilliseconds)
      [Console]::Out.Flush()
    }
    [void]$form.ShowDialog()
  } finally {
    $timer.Stop()
    $timer.Dispose()
    $form.Dispose()
    $script:form = $null
    Restore-HostWindow
  }

  try {
    if (-not $script:committed) { return @{ Status = 'CANCELLED' } }

    # Closing the overlay hands the foreground back to whatever owned it before,
    # which undoes the raise done on the way out; ask again now that it is gone.
    Start-Sleep -Milliseconds 150
    Activate-HostWindow

    $sel = $script:sel
    if ($sel.X -lt 0) { $sel.Width += $sel.X; $sel.X = 0 }
    if ($sel.Y -lt 0) { $sel.Height += $sel.Y; $sel.Y = 0 }
    if (($sel.X + $sel.Width) -gt $script:vs.Width) { $sel.Width = $script:vs.Width - $sel.X }
    if (($sel.Y + $sel.Height) -gt $script:vs.Height) { $sel.Height = $script:vs.Height - $sel.Y }
    if ($sel.Width -lt 4 -or $sel.Height -lt 4) { return @{ Status = 'CANCELLED' } }

    $file = Save-Crop $sel $OutDir
    Restore-HostWindow
    return @{ Status = 'OK'; Path = $file }
  } finally {
    if ($null -ne $script:measureG) { try { $script:measureG.Dispose() } catch { } }
    if ($null -ne $script:inkG) { try { $script:inkG.Dispose() } catch { } }
    if ($null -ne $script:inkBmp) { try { $script:inkBmp.Dispose() } catch { } }
    if ($null -ne $script:bmp) { try { $script:bmp.Dispose() } catch { } }
    $script:measureG = $null
    $script:inkG = $null
    $script:inkBmp = $null
    $script:bmp = $null
  }
}

# Relay one result line to the host. Flush matters: PowerShell buffers redirected
# stdout, and the host is blocked waiting for this line.
function Write-Result {
  param([string]$Status, [string]$Detail = '')
  [Console]::Out.WriteLine('RESULT|' + $Status + '|' + $Detail)
  [Console]::Out.Flush()
}

# Serve mode reports when the overlay is actually on screen, so the host (and a
# test) can tell the perceived click latency apart from the time spent waiting
# for the user.
$script:serveMode = [bool]$Serve
$script:gestureWatch = $null

# The first grab of a desktop this size allocates ~28MB and JITs the GDI
# entry points on the way; doing that once at spawn keeps the first click as
# quick as the tenth instead of paying ~1.2s on the first shot of the session.
function Initialize-CapturePath {
  try {
    $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $probe = New-Object System.Drawing.Bitmap(8, 8)
    $probeG = [System.Drawing.Graphics]::FromImage($probe)
    $probeG.CopyFromScreen($screen.X, $screen.Y, 0, 0, (New-Object System.Drawing.Size(8, 8)))
    $probeG.Dispose()
    $probe.Dispose()
    $full = New-Object System.Drawing.Bitmap($screen.Width, $screen.Height)
    $fullG = [System.Drawing.Graphics]::FromImage($full)
    $fullG.Clear([System.Drawing.Color]::Black)
    $fullG.Dispose()
    $full.Dispose()
  } catch { }
}

if ($Serve) {
  Set-Hotkey $Hotkey
  Set-Float $Float
  Initialize-CapturePath
  # Announce readiness only after the expensive part (process start, assembly
  # load, two Add-Type compiles) is behind us, so the host knows a click will be
  # served warm.
  [Console]::Out.WriteLine('READY')
  [Console]::Out.Flush()

  while ($true) {
    $line = [Console]::In.ReadLine()
    # EOF means the host went away; do not outlive it.
    if ($null -eq $line) { break }
    $line = $line.Trim()
    if ($line -eq '') { continue }
    if ($line -eq 'QUIT') { break }

    $parts = $line.Split('|')
    if ($parts[0] -eq 'FLOAT') {
      $mode = 'on'
      if ($parts.Count -gt 1) { $mode = $parts[1] }
      Set-Float $mode
      [Console]::Out.WriteLine('FLOATSTATE|ok|' + $mode)
      [Console]::Out.Flush()
      continue
    }

    if ($parts[0] -eq 'HOTKEY') {
      $spec = 'off'
      if ($parts.Count -gt 1) { $spec = $parts[1] }
      Set-Hotkey $spec
      [Console]::Out.WriteLine('HOTKEYSTATE|ok|' + $spec)
      [Console]::Out.Flush()
      continue
    }

    if ($parts[0] -ne 'CAPTURE') {
      Write-Result 'ERROR' ('unknown command: ' + $parts[0])
      continue
    }

    $delay = 0
    if ($parts.Count -gt 1) { [void][int]::TryParse($parts[1], [ref]$delay) }
    $full = $false
    if ($parts.Count -gt 2 -and $parts[2] -eq '1') { $full = $true }

    try {
      $script:gestureWatch = [System.Diagnostics.Stopwatch]::StartNew()
      $r = Invoke-OneCapture -OutDir $OutDir -TimeoutSeconds $TimeoutSeconds -FullScreen $full -DelaySeconds $delay
      if ($r.Status -eq 'OK') { Write-Result 'OK' $r.Path } else { Write-Result 'CANCELLED' }
    } catch {
      Write-Result 'ERROR' ($_.Exception.Message -replace "`r?`n", ' ')
    } finally {
      $script:gestureWatch = $null
    }
  }
  exit 0
}

try {
  $r = Invoke-OneCapture -OutDir $OutDir -TimeoutSeconds $TimeoutSeconds -FullScreen:$FullScreen -DelaySeconds $DelaySeconds
  if ($r.Status -eq 'OK') {
    Write-Output $r.Path
  } else {
    Write-Output 'CANCELLED'
  }
  exit 0
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
