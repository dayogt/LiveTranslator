using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using LiveTranslator.Windows.Services;

namespace LiveTranslator.Windows.Windows;

public partial class AiSettingsWindow : Window
{
    public event Action? ConfigSaved;

    public AiSettingsWindow()
    {
        InitializeComponent();
        ProviderCombo.ItemsSource = WritingAssistantService.Presets;
        LoadConfig();
    }

    private void LoadConfig()
    {
        var cfg = AiConfig.Load();
        var match = WritingAssistantService.Presets.FirstOrDefault(p => p.Id == cfg.Provider) ?? WritingAssistantService.Presets[0];
        ProviderCombo.SelectedItem = match;
        BaseUrlBox.Text = cfg.BaseUrl;
        ModelBox.Text = cfg.Model;
        ApiKeyBox.Password = cfg.ApiKey;
        StatusText.Text = cfg.IsConfigured
            ? $"当前状态：已启用 AI 深度润色（{cfg.Model}）"
            : "当前状态：免费 LanguageTool 拼写与语法纠错模式";
    }

    private AiConfig ReadForm()
    {
        var preset = ProviderCombo.SelectedItem as AiProviderPreset ?? WritingAssistantService.Presets[0];
        return new AiConfig
        {
            Provider = preset.Id,
            BaseUrl = BaseUrlBox.Text.Trim(),
            Model = ModelBox.Text.Trim(),
            ApiKey = ApiKeyBox.Password.Trim()
        };
    }

    private void ProviderCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ProviderCombo.SelectedItem is AiProviderPreset preset)
        {
            BaseUrlBox.Text = preset.DefaultUrl;
            ModelBox.Text = preset.DefaultModel;
        }
    }

    private async void Test_Click(object sender, RoutedEventArgs e)
    {
        var cfg = ReadForm();
        if (!cfg.IsConfigured)
        {
            StatusText.Foreground = Brushes.Orange;
            StatusText.Text = "请填写完整的 API 地址、模型名称和 API Key（本地 Ollama 可不填 Key）。";
            return;
        }
        TestBtn.IsEnabled = false;
        StatusText.Foreground = Brushes.LightGray;
        StatusText.Text = "正在测试连接...";
        try
        {
            var msg = await WritingAssistantService.Shared.TestConnectionAsync(cfg);
            StatusText.Foreground = Brushes.LightGreen;
            StatusText.Text = msg;
        }
        catch (Exception ex)
        {
            StatusText.Foreground = Brushes.Salmon;
            StatusText.Text = $"连接失败：{ex.Message}";
        }
        finally
        {
            TestBtn.IsEnabled = true;
        }
    }

    private void Clear_Click(object sender, RoutedEventArgs e)
    {
        ApiKeyBox.Password = "";
        ReadForm().Save();
        StatusText.Foreground = Brushes.LightGray;
        StatusText.Text = "已清除 API Key，切回免费拼写纠错模式。";
        ConfigSaved?.Invoke();
    }

    private void Save_Click(object sender, RoutedEventArgs e)
    {
        ReadForm().Save();
        ConfigSaved?.Invoke();
        Close();
    }
}
