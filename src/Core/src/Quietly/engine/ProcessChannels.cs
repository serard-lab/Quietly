using System.Collections;
using System.Diagnostics;
using System.Text;
namespace Quietly {
    /// <summary>Native iprocess channel contract used by the isolated runtime.</summary>
    public interface IProcessChannel : IDisposable {
        /// <summary>Native child input stream.</summary>
        Stream Input { get; }
        /// <summary>Native child output stream.</summary>
        Stream Output { get; }
        /// <summary>Native error stream, or Stream.Null for a merged terminal.</summary>
        Stream Error { get; }
        /// <summary>Identity of the owned native process.</summary>
        int Id { get; }
        /// <summary>Native exit code when known, otherwise null.</summary>
        int? ExitCode { get; }
        /// <summary>Whether the owned native child has exited.</summary>
        bool HasExited { get; }
        /// <summary>Native wait async contract used by the isolated runtime.</summary>
/// <param name="token">Cancellation requested by the owning operation.</param>
        Task WaitAsync(CancellationToken token);
        /// <summary>Native close input contract used by the isolated runtime.</summary>
        void CloseInput();
        /// <summary>Terminates only the process tree owned by this transport.</summary>
        void Kill();
    }
    /// <summary>Optional capability for transports backed by a terminal.</summary>
    public interface ITerminalChannel {
        /// <summary>True only when this instance owns a terminal.</summary>
        bool SupportsResize { get; }
        /// <summary>Changes the terminal dimensions.</summary>
        /// <param name="columns">Validated width.</param>
        /// <param name="rows">Validated height.</param>
        void Resize(int columns, int rows);
    }
    /// <summary>Native pipe channel contract used by the isolated runtime.</summary>
    public sealed class PipeChannel : IProcessChannel, ITerminalChannel {
        /// <summary>Native process contract used by the isolated runtime.</summary>
        readonly Process process = new();
        /// <summary>Native pty contract used by the isolated runtime.</summary>
        readonly bool pty;
        /// <summary>Native control contract used by the isolated runtime.</summary>
        System.Net.Sockets.Socket? control;
        /// <summary>Native control lock contract used by the isolated runtime.</summary>
        readonly object controlLock = new();
        /// <summary>Initializes ownership before asynchronous process startup.</summary>
        /// <param name="pty">Whether the verified Unix bridge is requested.</param>
        // Stryker disable once Block : only a Unix terminal request sets the flag; on Windows it stays false either way
        private PipeChannel(bool pty) { this.pty = pty; }
        /// <summary>Starts the owned process and asynchronously establishes the optional terminal control socket.</summary>
        /// <param name="executable">Resolved executable path.</param>
        /// <param name="arguments">Native argument vector.</param>
        /// <param name="directory">Native working directory.</param>
        /// <param name="environment">Child-only environment overrides.</param>
        /// <param name="redirectInput">Whether stdin is redirected.</param>
        /// <param name="helper">Verified Unix bridge path, or empty for pipes.</param>
        /// <param name="columns">Initial terminal columns.</param>
        /// <param name="rows">Initial terminal rows.</param>
        /// <param name="token">Startup cancellation.</param>
        internal static async Task<PipeChannel> StartAsync(string executable, string[] arguments, string directory, IDictionary environment, bool redirectInput, string helper, int columns, int rows, CancellationToken token) {
            bool pty = helper.Length != 0;
            var channel = new PipeChannel(pty);
            var process = channel.process;
            System.Net.Sockets.Socket? listener = null; string? socketPath = null;
            // Stryker disable once Conditional : only a Unix terminal request starts the bridge, which this host cannot run
            var start = new ProcessStartInfo(pty ? helper : executable) { WorkingDirectory = directory, UseShellExecute = false,
                // Stryker disable once Boolean : the flag only hides the console window of a child whose streams are redirected; no stream or status shows it
                CreateNoWindow = true,
                RedirectStandardInput = redirectInput || pty, RedirectStandardOutput = true, RedirectStandardError = true };
            // Stryker disable all : the terminal bridge, its control socket and their cleanup run only on Unix, which this host cannot run
            if (pty) {
                // A private directory keeps other local users from connecting to the control socket.
                socketPath = Path.Combine(PrivateDirectory.Create("quietly-pty-"), "control.sock");
                listener = new(System.Net.Sockets.AddressFamily.Unix, System.Net.Sockets.SocketType.Stream, System.Net.Sockets.ProtocolType.Unspecified);
                listener.Bind(new System.Net.Sockets.UnixDomainSocketEndPoint(socketPath)); listener.Listen(1);
                foreach (string argument in new[] { "--control", socketPath, "--columns", columns.ToString(), "--rows", rows.ToString(), "--", executable }) start.ArgumentList.Add(argument);
            }
            // Stryker restore all
            foreach (string argument in arguments) start.ArgumentList.Add(argument);
            foreach (DictionaryEntry entry in environment) { if (entry.Value is null) start.Environment.Remove((string)entry.Key); else start.Environment[(string)entry.Key] = Convert.ToString(entry.Value); }
            start.Environment["QUIETLY_TRACKING"] = "0"; start.Environment["QUIETLY_RECALL"] = "0";
            process.StartInfo = start;
            try {
                process.Start();
                // Stryker disable once all : only a Unix terminal request listens for the bridge
                if (listener is not null) {
                    channel.control = await listener.AcceptAsync(token).AsTask().WaitAsync(TimeSpan.FromSeconds(10), token);
                    channel.control.ReceiveTimeout = 10000; channel.control.SendTimeout = 10000;
                }
                return channel;
            } catch {
                // Stryker disable Statement : on Windows only a failed Process.Start lands here, which leaves no process to kill or release
                channel.Kill(); channel.Dispose();
                // Stryker restore Statement
                throw;
            }
            // Stryker disable once Block : the listener and the socket exist only for a Unix terminal request
            finally {
                // Stryker disable all : the listener and the socket exist only for a Unix terminal request
                listener?.Dispose();
                // The private directory holds only the socket, which no one else can remove.
                if (socketPath is not null) Directory.Delete(Path.GetDirectoryName(socketPath)!, true);
                // Stryker restore all
            }
        }
        /// <summary>Native child input stream.</summary>
        public Stream Input => process.StandardInput.BaseStream;
        /// <summary>Native child output stream.</summary>
        public Stream Output => process.StandardOutput.BaseStream;
        /// <summary>Native error stream, or Stream.Null for a merged terminal.</summary>
        public Stream Error => process.StandardError.BaseStream;
        /// <summary>Identity of the owned native process.</summary>
        public int Id => process.Id;
        /// <summary>Whether the owned native child has exited.</summary>
        public bool HasExited => process.HasExited;
        /// <summary>Native exit code when known, otherwise null.</summary>
        public int? ExitCode => HasExited ? process.ExitCode : null;
        /// <summary>Only a bridge-backed instance can be resized.</summary>
        public bool SupportsResize => pty;
        /// <summary>Native wait async contract used by the isolated runtime.</summary>
/// <param name="token">Cancellation requested by the owning operation.</param>
        public Task WaitAsync(CancellationToken token) => process.WaitForExitAsync(token);
        // Closing this pipe preserves ordering with all prior writes. A separate
        // control message could overtake bytes still buffered before the PTY bridge.
        /// <summary>Native close input contract used by the isolated runtime.</summary>
        public void CloseInput() { process.StandardInput.Close(); }
        // Stryker disable all : the control socket exists only for a Unix terminal request, which this host cannot run
        /// <summary>Native send control contract used by the isolated runtime.</summary>
/// <param name="socket">Connected control socket of the bridge.</param>
/// <param name="kind">Metadata record kind.</param>
/// <param name="columns">Terminal width in columns.</param>
/// <param name="rows">Terminal height in rows.</param>
/// <remarks>The bridge answers 0 for an applied size; another byte, or the end of the stream, is a refusal.</remarks>
        void SendControl(System.Net.Sockets.Socket socket, byte kind, int columns, int rows) {
            byte[] packet = new byte[] { kind, (byte)(columns >> 8), (byte)columns, (byte)(rows >> 8), (byte)rows };
            lock (controlLock) {
                // A blocking send writes the whole packet or throws once SendTimeout expires.
                socket.Send(packet);
                // A closed stream receives nothing and leaves the refusal byte in place.
                byte[] acknowledgement = [1];
                socket.Receive(acknowledgement);
                if (acknowledgement[0] != 0) throw new IOException("PTY resize was not acknowledged.");
            }
        }
        // Stryker restore all
        /// <summary>Native resize contract used by the isolated runtime.</summary>
/// <param name="columns">Terminal width in columns.</param>
/// <param name="rows">Terminal height in rows.</param>
        public void Resize(int columns, int rows) {
            // Only a bridge-backed channel has a control socket.
            if (control is null) throw new InvalidOperationException("Resize requires a terminal.");
            // Stryker disable once Statement : only a Unix terminal reaches the bridge's control socket
            SendControl(control, 1, columns, rows);
        }
        /// <summary>Terminates only the process tree owned by this transport.</summary>
        public void Kill() { try { process.Kill(true); } catch (InvalidOperationException) { } catch (System.ComponentModel.Win32Exception) { } }
        /// <summary>Releases native handles owned by this component.</summary>
        public void Dispose() {
            // Stryker disable once Statement : only a Unix terminal request opens the control socket
            control?.Dispose();
            process.Dispose();
        }
    }

}
