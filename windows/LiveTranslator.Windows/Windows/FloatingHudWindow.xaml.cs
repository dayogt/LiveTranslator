using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using LiveTranslator.Windows.Services;

namespace LiveTranslator.Windows.Windows;

public enum HudMode { Translate, Writing }

public partial class FloatingHudWindow : Window
{
    private readonly DispatcherTimer _debounceTimer;
    private CancellationTokenSource? _cts;
    private HudMode _mode = HudMode.Translate;
    private string _lastResultText = "";
    private WritingResult? _lastWritingResult;
    private bool _isPinned;
    private bool _canReplace;

    public event Action<string>? ReplaceRequested;

    public FloatingHudWindow()
    {
        InitializeComponent();

        LangCombo.ItemsSource = TranslatorEngine.AllLanguages;
        LangCombo.SelectedIndex = 0;

        StyleCombo.ItemsSource = WritingAssistantService.Styles;
        StyleCombo.SelectedIndex = 0;

        _debounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(350) };
        _debounceTimer.Tick += (_, _) =>
        {
            _debounceTimer.Stop();
            _ = ExecuteCurrentModeAsync();
        };

        Deactivated += (_, _) =>
        {
            if (!_isPinned && IsVisible) Hide();
        };
    }

    public void ShowWithText(string? text, HudMode mode, bool canReplaceSelection, bool focusInput)
    {
        _mode = mode;
        _canReplace = canReplaceSelection;
        TranslateTab.IsChecked = mode == HudMode.Translate;
        WritingTab.IsChecked = mode == HudMode.Writing;
        ApplyModeUi();

        // Position near mouse cursor within screen bounds
        var cursor = System.Windows.Forms.Control.MousePosition;
        var screen = System.Windows.Forms.Screen.FromPoint(cursor).WorkingArea;
        var dpi = VisualTreeHelper.GetDpi(this);
        double mx = cursor.X / dpi.DpiScaleX;
        double my = cursor.Y / dpi.DpiScaleY;
        double minX = screen.Left / dpi.DpiScaleX;
        double minY = screen.Top / dpi.DpiScaleY;
        double maxX = screen.Right / dpi.DpiScaleX;
        double maxY = screen.Bottom / dpi.DpiScaleY;

        Left = Math.Clamp(mx - Width * 0.25, minX + 12, maxX - Width - 12);
        Top = Math.Clamp(my + 20, minY + 12, maxY - Height - 12);

        Show();
        Activate();
        if (focusInput) SourceBox.Focus();

        if (text != null)
        {
            _debounceTimer.Stop();
            SourceBox.Text = text;
            if (!string.IsNullOrWhiteSpace(text))
                _ = ExecuteCurrentModeAsync();
            else
                SetPlainTarget("");
        }
    }

    private void ApplyModeUi()
    {
        bool isWriting = _mode == HudMode.Writing;
        LangCombo.Visibility = isWriting ? Visibility.Collapsed : Visibility.Visible;
        StyleCombo.Visibility = isWriting ? Visibility.Visible : Visibility.Collapsed;
        DiffCheck.Visibility = isWriting ? Visibility.Visible : Visibility.Collapsed;
        PolishBtn.Visibility = isWriting ? Visibility.Visible : Visibility.Collapsed;
        ReplaceBtn.Visibility = _canReplace ? Visibility.Visible : Visibility.Collapsed;
        if (!isWriting) NotesBox.Visibility = Visibility.Collapsed;
    }

    private async Task ExecuteCurrentModeAsync()
    {
        var input = SourceBox.Text.Trim();
        if (string.IsNullOrEmpty(input))
        {
            SetPlainTarget("");
            NotesBox.Visibility = Visibility.Collapsed;
            EngineBadge.Text = "";
            return;
        }

        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;

        if (_mode == HudMode.Translate)
        {
            var lang = (LangCombo.SelectedItem as TargetLanguageOption)?.Code ?? "auto";
            SetPlainTarget("翻译中...", Brushes.LightGray);
            try
            {
                var res = await TranslatorEngine.Shared.TranslateAsync(input, lang, ct);
                if (ct.IsCancellationRequested) return;
                _lastResultText = res.TranslatedText;
                SetPlainTarget(res.TranslatedText);
                EngineBadge.Text = $"{res.SourceLang} → {res.TargetLang}";
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                SetPlainTarget($"翻译失败：{ex.Message}", Brushes.Salmon);
            }
        }
        else
        {
            var style = StyleCombo.SelectedItem as WritingStyleOption ?? WritingAssistantService.Styles[0];
            SetPlainTarget("正在检查拼写与润色...", Brushes.LightGray);
            NotesBox.Visibility = Visibility.Collapsed;
            try
            {
                var res = await WritingAssistantService.Shared.ProcessAsync(input, style, ct);
                if (ct.IsCancellationRequested) return;
                _lastWritingResult = res;
                _lastResultText = res.CorrectedText;
                EngineBadge.Text = res.EngineLabel;
                RenderWritingResult(res);
                if (res.Notes.Count > 0)
                {
                    NotesBox.Text = string.Join("\n", res.Notes.Select(n => $"• {n}"));
                    NotesBox.Visibility = Visibility.Visible;
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                SetPlainTarget($"纠错/润色失败：{ex.Message}", Brushes.Salmon);
            }
        }
    }

    private void RenderWritingResult(WritingResult res)
    {
        if (DiffCheck.IsChecked == true && res.OriginalText != res.CorrectedText)
        {
            var doc = new FlowDocument { PagePadding = new Thickness(0) };
            var para = new Paragraph { Margin = new Thickness(0) };
            foreach (var seg in WritingAssistantService.ComputeWordDiff(res.OriginalText, res.CorrectedText))
            {
                var run = new Run(seg.Text);
                switch (seg.Kind)
                {
                    case DiffKind.Deleted:
                        run.Foreground = Brushes.Salmon;
                        run.TextDecorations = TextDecorations.Strikethrough;
                        run.Background = new SolidColorBrush(Color.FromArgb(40, 239, 68, 68));
                        break;
                    case DiffKind.Added:
                        run.Foreground = Brushes.LightGreen;
                        run.FontWeight = FontWeights.SemiBold;
                        run.Background = new SolidColorBrush(Color.FromArgb(40, 34, 197, 94));
                        break;
                    default:
                        run.Foreground = Brushes.White;
                        break;
                }
                para.Inlines.Add(run);
            }
            doc.Blocks.Add(para);
            TargetRichBox.Document = doc;
        }
        else
        {
            SetPlainTarget(res.CorrectedText);
        }
    }

    private void SetPlainTarget(string text, Brush? color = null)
    {
        var doc = new FlowDocument { PagePadding = new Thickness(0) };
        doc.Blocks.Add(new Paragraph(new Run(text) { Foreground = color ?? Brushes.White }) { Margin = new Thickness(0) });
        TargetRichBox.Document = doc;
    }

    private void ModeTab_Changed(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded) return;
        _mode = WritingTab.IsChecked == true ? HudMode.Writing : HudMode.Translate;
        ApplyModeUi();
        if (!string.IsNullOrWhiteSpace(SourceBox.Text))
            _ = ExecuteCurrentModeAsync();
    }

    private void LangCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (IsLoaded && _mode == HudMode.Translate && !string.IsNullOrWhiteSpace(SourceBox.Text))
            _ = ExecuteCurrentModeAsync();
    }

    private void StyleCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (IsLoaded && _mode == HudMode.Writing && !string.IsNullOrWhiteSpace(SourceBox.Text))
            _ = ExecuteCurrentModeAsync();
    }

    private void SourceBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded) return;
        if (_mode == HudMode.Translate)
        {
            _debounceTimer.Stop();
            _debounceTimer.Start();
        }
    }

    private void DiffCheck_Click(object sender, RoutedEventArgs e)
    {
        if (_lastWritingResult != null) RenderWritingResult(_lastWritingResult);
    }

    private void PolishBtn_Click(object sender, RoutedEventArgs e) => _ = ExecuteCurrentModeAsync();

    private void SettingsBtn_Click(object sender, RoutedEventArgs e)
    {
        var win = new AiSettingsWindow();
        win.ConfigSaved += () => { if (_mode == HudMode.Writing) _ = ExecuteCurrentModeAsync(); };
        win.ShowDialog();
    }

    private void PinBtn_Click(object sender, RoutedEventArgs e)
    {
        _isPinned = !_isPinned;
        PinBtn.Opacity = _isPinned ? 1.0 : 0.55;
    }

    private void CloseBtn_Click(object sender, RoutedEventArgs e) => Hide();

    private void CopyBtn_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrEmpty(_lastResultText)) return;
        Clipboard.SetText(_lastResultText);
        CopyBtn.Content = "已复制✓";
        var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.2) };
        t.Tick += (_, _) => { CopyBtn.Content = "复制"; t.Stop(); };
        t.Start();
    }

    private void ReplaceBtn_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(_lastResultText)) return;
        Hide();
        ReplaceRequested?.Invoke(_lastResultText);
    }

    private void Window_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { Hide(); e.Handled = true; }
        else if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
        {
            _ = ExecuteCurrentModeAsync();
            e.Handled = true;
        }
    }

    private void Window_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ButtonState == MouseButtonState.Pressed) DragMove();
    }
}
