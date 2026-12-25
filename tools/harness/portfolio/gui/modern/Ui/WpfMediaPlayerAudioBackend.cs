#nullable enable
using System;
using System.Windows.Media;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.Ui
{
    /// <summary>
    /// <see cref="IAudioPlaybackBackend"/> over the WPF <see cref="MediaPlayer"/> (wav, mp3, m4a, wma through the
    /// codecs Windows already has). Must be created and used on the UI thread.
    /// </summary>
    public sealed class WpfMediaPlayerAudioBackend : IAudioPlaybackBackend
    {
        private readonly MediaPlayer _player = new MediaPlayer();
        private bool _disposed;

        public WpfMediaPlayerAudioBackend()
        {
            _player.MediaOpened += (_, _) => MediaOpened?.Invoke(this, EventArgs.Empty);
            _player.MediaEnded += (_, _) => MediaEnded?.Invoke(this, EventArgs.Empty);
            _player.MediaFailed += (_, e) =>
                MediaFailed?.Invoke(this, new AudioPlaybackFailedEventArgs(e.ErrorException?.Message ?? string.Empty));
        }

        public event EventHandler? MediaOpened;
        public event EventHandler? MediaEnded;
        public event EventHandler<AudioPlaybackFailedEventArgs>? MediaFailed;

        public TimeSpan Position => _player.Position;

        public TimeSpan? Duration => _player.NaturalDuration.HasTimeSpan ? _player.NaturalDuration.TimeSpan : null;

        public void Open(string path) => _player.Open(new Uri(path, UriKind.Absolute));

        public void Play() => _player.Play();

        public void Pause() => _player.Pause();

        public void Stop() => _player.Stop();

        public void Seek(TimeSpan position) => _player.Position = position;

        public void Close() => _player.Close();

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _player.Close();
        }
    }
}
