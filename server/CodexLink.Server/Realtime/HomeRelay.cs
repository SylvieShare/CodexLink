using System.Diagnostics;
using CodexLink.Server.Security;

namespace CodexLink.Server.Realtime;

/// Keep one restricted outbound forward alive for an explicitly configured relay.
/// The VM receives encrypted TLS records, not the gateway's key or chat data.
public sealed class HomeRelay(LanHttps lan, string keyFile, ILogger<HomeRelay> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (lan.Remote is null || !File.Exists(keyFile)) throw new InvalidOperationException("Не найден ключ выделенного SSH-туннеля.");
        var backoff = 2;
        while (!stoppingToken.IsCancellationRequested)
        {
            var started = Stopwatch.StartNew();
            var info = new ProcessStartInfo("ssh") { UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardError = true, RedirectStandardOutput = true, RedirectStandardInput = true };
            foreach (var arg in new[] { "-N", "-T", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=yes",
                "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3", "-o", "ConnectTimeout=8",
                "-o", "LogLevel=ERROR", "-i", keyFile, "-R", $"127.0.0.1:47824:{lan.Url.Host}:{lan.Url.Port}", "codexlink-tunnel@" + lan.Remote.Host })
                info.ArgumentList.Add(arg);
            using var child = new Process { StartInfo = info };
            var launched = false;
            try
            {
                launched = child.Start();
                child.StandardInput.Close();
                child.BeginErrorReadLine();
                child.BeginOutputReadLine();
                await child.WaitForExitAsync(stoppingToken);
                logger.LogWarning("Завершилось подключение к ретранслятору (код {Code}).", child.ExitCode);
            }
            catch (Exception e) when (e is IOException or System.ComponentModel.Win32Exception)
            { logger.LogWarning("Не удалось запустить SSH-туннель ({Kind}).", e.GetType().Name); }
            finally
            {
                if (launched && !child.HasExited) { child.Kill(); await child.WaitForExitAsync(CancellationToken.None); }
            }
            if (started.Elapsed > TimeSpan.FromMinutes(1)) backoff = 2;
            await Task.Delay(TimeSpan.FromSeconds(backoff), stoppingToken);
            backoff = Math.Min(30, backoff * 2);
        }
    }
}
