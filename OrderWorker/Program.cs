using System.Diagnostics;
using System.Text;
using GracefulShutdownLab;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using RabbitMQ.Client;

var builder = Host.CreateApplicationBuilder(args);

// Configure the host shutdown time budget.
builder.Services.Configure<HostOptions>(options =>
    options.ShutdownTimeout = TimeSpan.FromSeconds(25));

// Register OrderWorker as a background service.
builder.Services.AddHostedService<OrderWorker>();

// Build and start the application host.
await builder.Build().RunAsync();

public sealed class OrderWorker : BackgroundService
{
    private readonly string _queue = Environment.GetEnvironmentVariable("QUEUE_NAME") ?? "lab-default";
    private readonly bool _autoAck = bool.Parse(Environment.GetEnvironmentVariable("AUTO_ACK") ?? "false");
    private readonly bool _graceful = bool.Parse(Environment.GetEnvironmentVariable("GRACEFUL_SHUTDOWN") ?? "true");
    private readonly int _seconds = int.Parse(Environment.GetEnvironmentVariable("TASK_SECONDS") ?? "20");
    private readonly bool _allowCrash = bool.Parse(Environment.GetEnvironmentVariable("ALLOW_LAB_CRASH") ?? "false");
    private readonly string _pod = Environment.GetEnvironmentVariable("HOSTNAME") ?? "local";
    private readonly string _instance = Guid.NewGuid().ToString("N")[..8];
    private const string ReadyFile = "/tmp/worker-ready";
    private const string CrashFile = "/tmp/lab-crash-request";

    private void Log(string message)
    {
        Console.WriteLine($"{DateTimeOffset.UtcNow:O} pod={_pod} instance={_instance} {message}");
        Console.Out.Flush();
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Let the host start while the worker establishes its broker connection.
        await Task.Yield();
        File.Delete(ReadyFile);
        using var monitorCancellation = new CancellationTokenSource();
        var monitor = MonitorCrashAsync(monitorCancellation.Token);
        try
        {
            using var connection = await ConnectAsync(stoppingToken);
            using var channel = connection.CreateModel();
            Broker.Declare(channel, _queue);
            Log($"EVENT=READY queue={_queue} autoAck={_autoAck} graceful={_graceful} taskSeconds={_seconds}");
            File.WriteAllText(ReadyFile, "ready");

            // Stop fetching new messages after shutdown is requested.
            while (!stoppingToken.IsCancellationRequested)
            {
                 // Fetch one message using the configured ACK mode.
                var delivery = channel.BasicGet(_queue, autoAck: _autoAck);

                // Wait if the queue is empty.
                if (delivery is null)
                {
                    await Task.Delay(200, stoppingToken);
                    continue;
                }

                var id = Encoding.UTF8.GetString(delivery.Body.Span);
                var timer = Stopwatch.StartNew();

                 // Record RabbitMQ's redelivery flag.
                Log($"EVENT=START id={id} redelivered={delivery.Redelivered.ToString().ToLowerInvariant()}");
                try
                {
                    // Graceful mode allows the current task to finish.
                    // Immediate mode cancels the task when shutdown is requested.
                    var workToken = _graceful ? CancellationToken.None : stoppingToken;

                    // Simulate 20 seconds of business processing.
                    await Task.Delay(TimeSpan.FromSeconds(_seconds), workToken);
                    Log($"EVENT=COMPLETE id={id} elapsedMs={timer.ElapsedMilliseconds}");
                     // Send Manual ACK only after successful processing.
                    if (!_autoAck)
                    {
                       
                        channel.BasicAck(delivery.DeliveryTag, multiple: false);
                        Log($"EVENT=ACK_SENT id={id}");
                    }
                }
                catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
                {
                    Log($"EVENT=INTERRUPTED id={id} elapsedMs={timer.ElapsedMilliseconds}");
                   // Do not send Manual ACK for an interrupted task.
                   // Unacknowledged messages are requeued when the channel or connection closes.
                    break;
                }
            }
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested) { }
        catch (Exception ex)
        {
            Log($"EVENT=ERROR type={ex.GetType().Name} message={ex.Message}");
            // Exit nonzero so an unexpected broker error cannot look like success.
            Environment.ExitCode = 1;
            throw;
        }
        finally
        {
            File.Delete(ReadyFile);
            monitorCancellation.Cancel();
            await monitor;
            Log("EVENT=WORKER_EXIT");
        }
    }

    public override Task StopAsync(CancellationToken cancellationToken)
    {
        File.Delete(ReadyFile);
        Log("EVENT=SHUTDOWN_REQUESTED");
        // The base implementation cancels ExecuteAsync's stoppingToken and waits.
        return base.StopAsync(cancellationToken);
    }

    private async Task<IConnection> ConnectAsync(CancellationToken token)
    {
        while (true)
        {
            token.ThrowIfCancellationRequested();
            try { return Broker.Factory().CreateConnection(); }
            catch (Exception ex) when (!token.IsCancellationRequested)
            {
                Log($"EVENT=CONNECT_RETRY type={ex.GetType().Name}");
                await Task.Delay(1000, token);
            }
        }
    }

    private async Task MonitorCrashAsync(CancellationToken token)
    {
        if (!_allowCrash) return;
        try
        {
            while (!token.IsCancellationRequested)
            {
                if (File.Exists(CrashFile))
                {
                    File.Delete(CrashFile);
                    Log("EVENT=FORCED_CRASH");
                    // FailFast terminates without running normal shutdown or finally blocks.
                    Environment.FailFast("Intentional local lab crash (experiment E).");
                }
                await Task.Delay(100, token);
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
    }
}
