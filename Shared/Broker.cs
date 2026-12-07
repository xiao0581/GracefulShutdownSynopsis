using RabbitMQ.Client;

namespace GracefulShutdownLab;

public static class Broker
{
    public static ConnectionFactory Factory() => new()
    {
        HostName = Environment.GetEnvironmentVariable("RABBITMQ_HOST") ?? "localhost",
        UserName = Environment.GetEnvironmentVariable("RABBITMQ_USER") ?? "lab",
        Password = Environment.GetEnvironmentVariable("RABBITMQ_PASSWORD") ?? "local-lab-only",
        AutomaticRecoveryEnabled = false,
        RequestedHeartbeat = TimeSpan.FromSeconds(10),
        RequestedConnectionTimeout = TimeSpan.FromSeconds(5)
    };

    public static void Declare(IModel channel, string queue) =>
        channel.QueueDeclare(queue, durable: true, exclusive: false,
            autoDelete: false, arguments: null);
}
