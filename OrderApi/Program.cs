using System.Text;
using System.Text.RegularExpressions;
using GracefulShutdownLab;
using RabbitMQ.Client;

var builder = WebApplication.CreateBuilder(args);
var app = builder.Build();

app.MapGet("/health", () => Results.Ok(new { status = "up" }));

// The queue and message ID are supplied by the isolated experiment runner.
app.MapPost("/orders", IResult (OrderRequest order) =>
{
    if (string.IsNullOrEmpty(order.Queue) ||
        !Regex.IsMatch(order.Queue, @"^lab-[a-z0-9-]{1,80}$") ||
        string.IsNullOrEmpty(order.Id) ||
        !Regex.IsMatch(order.Id, @"^[a-zA-Z0-9-]{1,80}$"))
        return Results.BadRequest("Invalid lab queue or order ID.");

    try
    {
        // Each request owns its broker connection and channel.
        using var connection = Broker.Factory().CreateConnection();
        using var channel = connection.CreateModel();
        Broker.Declare(channel, order.Queue);
        channel.ConfirmSelect();
        var properties = channel.CreateBasicProperties();
        properties.Persistent = true;
        properties.MessageId = order.Id;
        properties.ContentType = "text/plain";
        channel.BasicPublish("", order.Queue, true, properties,
            Encoding.UTF8.GetBytes(order.Id));
        // A publisher confirm is separate from the worker's consumer ACK.
        channel.WaitForConfirmsOrDie(TimeSpan.FromSeconds(5));
        Console.WriteLine($"{DateTimeOffset.UtcNow:O} EVENT=PUBLISHED id={order.Id} queue={order.Queue}");
        return Results.Accepted(value: new { order.Id, order.Queue, confirmed = true });
    }
    catch (Exception ex)
    {
        app.Logger.LogError(ex, "Publish failed or outcome is unknown");
        // Do not automatically retry: the message may have reached the broker.
        return Results.Problem("Publish failed or outcome is unknown.", statusCode: 503);
    }
});

app.Run();

public record OrderRequest(string Queue, string Id);
