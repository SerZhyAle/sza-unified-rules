#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;

namespace PQShell.Modern.Workbench
{
    public enum TicketAudioPlaybackState
    {
        None = 0,
        Ready = 1,
        Playing = 2,
        Paused = 3,
        Stopped = 4,
        /// <summary>Built-in playback is unavailable for this file; the notice explains why.</summary>
        Fallback = 5
    }

    public sealed class AudioPlaybackFailedEventArgs : EventArgs
    {
        public AudioPlaybackFailedEventArgs(string message)
        {
            Message = message ?? string.Empty;
        }

        public string Message { get; }
    }

    /// <summary>Injectable playback engine so the controller state machine runs headless; the WPF host wraps <c>MediaPlayer</c>.</summary>
    public interface IAudioPlaybackBackend : IDisposable
    {
        event EventHandler? MediaOpened;
        event EventHandler? MediaEnded;
        event EventHandler<AudioPlaybackFailedEventArgs>? MediaFailed;

        TimeSpan Position { get; }
        TimeSpan? Duration { get; }

        void Open(string path);
        void Play();
        void Pause();
        void Stop();
        void Seek(TimeSpan position);
        void Close();
    }

    /// <summary>
    /// Play/Pause/Stop/Seek state machine for voice recordings attached to a ticket. An unsupported codec or a
    /// missing or failing file never throws: the controller lands in <see cref="TicketAudioPlaybackState.Fallback"/>
    /// with a notice and, when the file exists, offers the system's default player instead.
    /// </summary>
    public sealed class TicketAudioPlayerController : IDisposable
    {
        public static readonly IReadOnlyList<string> BuiltInExtensions = new[] { ".wav", ".mp3", ".m4a", ".wma" };

        private readonly IAudioPlaybackBackend _backend;
        private readonly Func<string, bool>? _defaultPlayerLauncher;
        private bool _disposed;

        public TicketAudioPlayerController(IAudioPlaybackBackend backend, Func<string, bool>? defaultPlayerLauncher = null)
        {
            _backend = backend ?? throw new ArgumentNullException(nameof(backend));
            _defaultPlayerLauncher = defaultPlayerLauncher;
            _backend.MediaOpened += OnMediaOpened;
            _backend.MediaEnded += OnMediaEnded;
            _backend.MediaFailed += OnMediaFailed;
        }

        public event EventHandler? StateChanged;

        public TicketAudioPlaybackState State { get; private set; } = TicketAudioPlaybackState.None;
        public string CurrentPath { get; private set; } = string.Empty;
        public string Notice { get; private set; } = string.Empty;

        public bool IsLoaded => State == TicketAudioPlaybackState.Ready || State == TicketAudioPlaybackState.Playing
            || State == TicketAudioPlaybackState.Paused || State == TicketAudioPlaybackState.Stopped;
        public bool CanPlay => State == TicketAudioPlaybackState.Ready || State == TicketAudioPlaybackState.Paused || State == TicketAudioPlaybackState.Stopped;
        public bool CanPause => State == TicketAudioPlaybackState.Playing;
        public bool CanStop => State == TicketAudioPlaybackState.Playing || State == TicketAudioPlaybackState.Paused;
        public bool CanSeek => IsLoaded;
        public bool CanOpenInDefaultPlayer => CurrentPath.Length > 0 && File.Exists(CurrentPath) && _defaultPlayerLauncher != null;

        public TimeSpan Position => IsLoaded ? SafePosition() : TimeSpan.Zero;
        public TimeSpan? Duration => IsLoaded ? SafeDuration() : null;
        public string ElapsedDisplay => FormatTime(Position);
        public string TotalDisplay => Duration.HasValue ? FormatTime(Duration.Value) : "--:--";

        public static bool IsBuiltInSupported(string? path)
        {
            string ext = Path.GetExtension(path ?? string.Empty);
            foreach (string supported in BuiltInExtensions)
            {
                if (string.Equals(supported, ext, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        public static string FormatTime(TimeSpan value)
        {
            if (value < TimeSpan.Zero) value = TimeSpan.Zero;
            return value.TotalHours >= 1
                ? string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}:{2:00}", (int)value.TotalHours, value.Minutes, value.Seconds)
                : string.Format(CultureInfo.InvariantCulture, "{0}:{1:00}", value.Minutes, value.Seconds);
        }

        public void Load(string? path)
        {
            ThrowIfDisposed();
            CloseCurrent();
            CurrentPath = path ?? string.Empty;
            Notice = string.Empty;

            if (CurrentPath.Length == 0)
            {
                SetState(TicketAudioPlaybackState.None);
                return;
            }
            if (!File.Exists(CurrentPath))
            {
                Notice = "Audio file is missing: " + CurrentPath;
                SetState(TicketAudioPlaybackState.Fallback);
                return;
            }
            if (!IsBuiltInSupported(CurrentPath))
            {
                Notice = "Built-in playback does not support '" + Path.GetExtension(CurrentPath) + "' files; open it in the default player.";
                SetState(TicketAudioPlaybackState.Fallback);
                return;
            }
            try
            {
                _backend.Open(CurrentPath);
                SetState(TicketAudioPlaybackState.Ready);
            }
            catch (Exception ex) when (IsBackendFailure(ex))
            {
                Notice = "Playback could not start: " + ex.Message;
                SetState(TicketAudioPlaybackState.Fallback);
            }
        }

        public bool Play()
        {
            if (_disposed || !CanPlay) return false;
            return RunBackend(_backend.Play, TicketAudioPlaybackState.Playing);
        }

        public bool Pause()
        {
            if (_disposed || !CanPause) return false;
            return RunBackend(_backend.Pause, TicketAudioPlaybackState.Paused);
        }

        public bool TogglePlayPause()
        {
            return CanPause ? Pause() : Play();
        }

        public bool Stop()
        {
            if (_disposed || !CanStop) return false;
            return RunBackend(_backend.Stop, TicketAudioPlaybackState.Stopped);
        }

        /// <summary>Moves the playhead, clamped to the known duration; the play/pause state is kept.</summary>
        public bool Seek(TimeSpan position)
        {
            if (_disposed || !CanSeek) return false;
            TimeSpan target = position < TimeSpan.Zero ? TimeSpan.Zero : position;
            TimeSpan? total = SafeDuration();
            if (total.HasValue && target > total.Value) target = total.Value;
            try
            {
                _backend.Seek(target);
            }
            catch (Exception ex) when (IsBackendFailure(ex))
            {
                Fail(ex.Message);
                return false;
            }
            RaiseStateChanged();
            return true;
        }

        public bool SeekRelative(TimeSpan delta)
        {
            return Seek(Position + delta);
        }

        /// <summary>Timer hook for the UI: raises <see cref="StateChanged"/> while playing so the bar redraws the elapsed time.</summary>
        public void Tick()
        {
            if (!_disposed && State == TicketAudioPlaybackState.Playing) RaiseStateChanged();
        }

        public bool OpenInDefaultPlayer()
        {
            if (_disposed || !CanOpenInDefaultPlayer) return false;
            try
            {
                return _defaultPlayerLauncher!(CurrentPath);
            }
            catch (Exception ex) when (IsBackendFailure(ex))
            {
                Notice = "Could not open the default player: " + ex.Message;
                RaiseStateChanged();
                return false;
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _backend.MediaOpened -= OnMediaOpened;
            _backend.MediaEnded -= OnMediaEnded;
            _backend.MediaFailed -= OnMediaFailed;
            _backend.Dispose();
        }

        private bool RunBackend(Action action, TicketAudioPlaybackState next)
        {
            try
            {
                action();
            }
            catch (Exception ex) when (IsBackendFailure(ex))
            {
                Fail(ex.Message);
                return false;
            }
            SetState(next);
            return true;
        }

        private void CloseCurrent()
        {
            if (!IsLoaded && State != TicketAudioPlaybackState.Fallback) return;
            try
            {
                if (IsLoaded) _backend.Close();
            }
            catch (Exception ex) when (IsBackendFailure(ex))
            {
                // The previous file is being abandoned; a failing close must not block the next load.
            }
        }

        private TimeSpan SafePosition()
        {
            try { return _backend.Position; }
            catch (Exception ex) when (IsBackendFailure(ex)) { return TimeSpan.Zero; }
        }

        private TimeSpan? SafeDuration()
        {
            try { return _backend.Duration; }
            catch (Exception ex) when (IsBackendFailure(ex)) { return null; }
        }

        private void Fail(string message)
        {
            Notice = "Playback failed: " + message;
            SetState(TicketAudioPlaybackState.Fallback);
        }

        private void OnMediaOpened(object? sender, EventArgs e) => RaiseStateChanged();

        private void OnMediaEnded(object? sender, EventArgs e)
        {
            if (State != TicketAudioPlaybackState.Playing) return;
            try { _backend.Stop(); }
            catch (Exception ex) when (IsBackendFailure(ex)) { }
            SetState(TicketAudioPlaybackState.Stopped);
        }

        private void OnMediaFailed(object? sender, AudioPlaybackFailedEventArgs e)
        {
            Fail(string.IsNullOrWhiteSpace(e.Message) ? "the codec or file is not supported" : e.Message);
        }

        private void SetState(TicketAudioPlaybackState state)
        {
            State = state;
            RaiseStateChanged();
        }

        private void RaiseStateChanged() => StateChanged?.Invoke(this, EventArgs.Empty);

        private static bool IsBackendFailure(Exception ex)
        {
            return ex is IOException || ex is InvalidOperationException || ex is NotSupportedException
                || ex is UnauthorizedAccessException || ex is ArgumentException || ex is System.ComponentModel.Win32Exception;
        }

        private void ThrowIfDisposed()
        {
            if (_disposed) throw new ObjectDisposedException(nameof(TicketAudioPlayerController));
        }
    }
}
