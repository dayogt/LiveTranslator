using System.IO;
using NAudio.Wave;

namespace LiveTranslator.Windows.Services;

public enum WinAudioSource
{
    SystemLoopback,
    Microphone
}

/// <summary>
/// Zero-virtual-driver Windows audio recorder using NAudio WASAPI Loopback (system audio) & WASAPI Capture (mic).
/// Exports clean WAV recordings to ~/Videos/LiveTranslator/.
/// </summary>
public sealed class AudioCaptureService : IDisposable
{
    private IWaveIn? _capture;
    private WaveFileWriter? _writer;
    private string? _currentPath;
    private readonly object _lock = new();

    public bool IsRecording { get; private set; }
    public event Action<float>? LevelChanged;
    public event Action<string>? RecordingStopped;

    public static string OutputDirectory
    {
        get
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "LiveTranslator");
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    public string StartRecording(WinAudioSource source)
    {
        StopRecording();

        var timestamp = DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss");
        var tag = source == WinAudioSource.SystemLoopback ? "SystemAudio" : "MicAudio";
        _currentPath = Path.Combine(OutputDirectory, $"Recording_{tag}_{timestamp}.wav");

        _capture = source == WinAudioSource.SystemLoopback
            ? new WasapiLoopbackCapture()
            : new WasapiCapture();

        _writer = new WaveFileWriter(_currentPath, _capture.WaveFormat);

        _capture.DataAvailable += (_, e) =>
        {
            lock (_lock)
            {
                _writer?.Write(e.Buffer, 0, e.BytesRecorded);
            }
            LevelChanged?.Invoke(ComputeRmsLevel(e.Buffer, e.BytesRecorded, _capture.WaveFormat));
        };

        _capture.RecordingStopped += (_, _) =>
        {
            string? savedPath;
            lock (_lock)
            {
                _writer?.Dispose();
                _writer = null;
                _capture?.Dispose();
                _capture = null;
                IsRecording = false;
                savedPath = _currentPath;
            }
            if (!string.IsNullOrEmpty(savedPath))
                RecordingStopped?.Invoke(savedPath);
        };

        IsRecording = true;
        _capture.StartRecording();
        return _currentPath;
    }

    public void StopRecording()
    {
        lock (_lock)
        {
            if (!IsRecording) return;
            _capture?.StopRecording();
        }
    }

    private static float ComputeRmsLevel(byte[] buffer, int bytesRecorded, WaveFormat format)
    {
        if (bytesRecorded < 4 || format.Encoding != WaveFormatEncoding.IeeeFloat) return 0f;
        double sum = 0;
        int count = bytesRecorded / 4;
        for (int i = 0; i + 3 < bytesRecorded; i += 4)
        {
            float sample = BitConverter.ToSingle(buffer, i);
            sum += sample * sample;
        }
        float rms = (float)Math.Sqrt(sum / Math.Max(1, count));
        return Math.Min(1.0f, rms * 5.0f);
    }

    public void Dispose() => StopRecording();
}
