using System.Diagnostics;
using System.Drawing;
using System.Windows;
using LiveTranslator.Windows.Services;
using LiveTranslator.Windows.Windows;
using Forms = System.Windows.Forms;

namespace LiveTranslator.Windows;

public partial class App : Application
{
    private Forms.NotifyIcon? _trayIcon;
    private GlobalHotKeyHost? _hotKeys;
    private FloatingHudWindow? _hud;
    private AudioCaptureService? _audioRecorder;
    private Forms.ToolStripMenuItem? _recordAudioItem;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _hud = new FloatingHudWindow();
        _hud.ReplaceRequested += ReplaceSelectionAsync;

        _audioRecorder = new AudioCaptureService();
        _audioRecorder.RecordingStopped += path =>
        {
            Dispatcher.BeginInvoke(() =>
            {
                if (_recordAudioItem != null) _recordAudioItem.Text = "开始纯录音 (系统内录 .wav)  Ctrl+Alt+L";
                _trayIcon?.ShowBalloonTip(3000, "LiveTranslator 录音已保存", path, Forms.ToolTipIcon.Info);
            });
        };

        SetupTrayIcon();
        SetupHotKeys();
    }

    private void SetupTrayIcon()
    {
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("划词翻译  (Ctrl+Alt+T)", null, (_, _) => TriggerSelection(HudMode.Translate));
        menu.Items.Add("写作拼写纠正与润色  (Ctrl+Alt+P)", null, (_, _) => TriggerSelection(HudMode.Writing));
        menu.Items.Add("实时输入翻译窗  (Ctrl+Alt+I)", null, (_, _) => _hud?.ShowWithText(null, HudMode.Translate, false, true));
        menu.Items.Add(new Forms.ToolStripSeparator());

        _recordAudioItem = new Forms.ToolStripMenuItem("开始纯录音 (系统内录 .wav)  Ctrl+Alt+L", null, (_, _) => ToggleAudioRecording());
        menu.Items.Add(_recordAudioItem);
        menu.Items.Add("打开录音输出目录", null, (_, _) =>
            Process.Start(new ProcessStartInfo("explorer.exe", AudioCaptureService.OutputDirectory) { UseShellExecute = true }));

        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("AI 润色设置 (BYOK)...", null, (_, _) => new AiSettingsWindow().ShowDialog());
        menu.Items.Add("退出 LiveTranslator", null, (_, _) => Shutdown());

        _trayIcon = new Forms.NotifyIcon
        {
            Icon = SystemIcons.Application,
            Text = "LiveTranslator (Ctrl+Alt+T 翻译 · Ctrl+Alt+P 润色 · Ctrl+Alt+L 内录)",
            Visible = true,
            ContextMenuStrip = menu
        };
        _trayIcon.DoubleClick += (_, _) => _hud?.ShowWithText(null, HudMode.Translate, false, true);
    }

    private void SetupHotKeys()
    {
        _hotKeys = new GlobalHotKeyHost();
        const uint mods = GlobalHotKeyHost.MOD_CONTROL | GlobalHotKeyHost.MOD_ALT;
        _hotKeys.Register(1, mods, 0x54, () => TriggerSelection(HudMode.Translate)); // Ctrl+Alt+T
        _hotKeys.Register(2, mods, 0x50, () => TriggerSelection(HudMode.Writing));   // Ctrl+Alt+P
        _hotKeys.Register(3, mods, 0x49, () => _hud?.ShowWithText(null, HudMode.Translate, false, true)); // Ctrl+Alt+I
        _hotKeys.Register(4, mods, 0x4C, ToggleAudioRecording);                      // Ctrl+Alt+L
    }

    private async void TriggerSelection(HudMode mode)
    {
        string? prevClip = null;
        try { if (Clipboard.ContainsText()) prevClip = Clipboard.GetText(); } catch { }

        GlobalHotKeyHost.SimulateCtrlC();
        await Task.Delay(140);

        string? grabbed = null;
        try { if (Clipboard.ContainsText()) grabbed = Clipboard.GetText(); } catch { }

        bool gotNew = !string.IsNullOrWhiteSpace(grabbed) && grabbed != prevClip;
        if (gotNew && prevClip != null)
        {
            try { Clipboard.SetText(prevClip); } catch { }
        }

        var text = gotNew ? grabbed : prevClip;
        _hud?.ShowWithText(text ?? "", mode, canReplaceSelection: gotNew, focusInput: string.IsNullOrWhiteSpace(text));
    }

    private async void ReplaceSelectionAsync(string replacement)
    {
        string? prevClip = null;
        try { if (Clipboard.ContainsText()) prevClip = Clipboard.GetText(); } catch { }
        try { Clipboard.SetText(replacement); } catch { }

        await Task.Delay(120);
        GlobalHotKeyHost.SimulateCtrlV();

        if (prevClip != null)
        {
            await Task.Delay(350);
            try { Clipboard.SetText(prevClip); } catch { }
        }
    }

    private void ToggleAudioRecording()
    {
        if (_audioRecorder == null) return;
        if (_audioRecorder.IsRecording)
        {
            _audioRecorder.StopRecording();
        }
        else
        {
            _audioRecorder.StartRecording(WinAudioSource.SystemLoopback);
            if (_recordAudioItem != null) _recordAudioItem.Text = "⏹ 停止纯录音 (.wav)  Ctrl+Alt+L";
            _trayIcon?.ShowBalloonTip(2000, "LiveTranslator 正在内录", "正在免虚拟声卡录制系统声音，再次按 Ctrl+Alt+L 停止。", Forms.ToolTipIcon.Info);
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _audioRecorder?.Dispose();
        _hotKeys?.Dispose();
        if (_trayIcon != null)
        {
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }
        base.OnExit(e);
    }
}
