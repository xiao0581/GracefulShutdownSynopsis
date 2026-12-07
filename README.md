# Graceful Shutdown in Kubernetes

A system integration project exploring message processing reliability using RabbitMQ, .NET 8 and Kubernetes.

## Overview

The project investigates how message acknowledgements and graceful shutdown affect message processing during Kubernetes rolling updates and unexpected worker crashes.

## Technologies

- C# / .NET 8
- RabbitMQ
- Docker
- Kubernetes
- PowerShell

## Experiments

- Auto ACK vs. Manual ACK
- Graceful vs. immediate shutdown
- Kubernetes termination grace period
- Message redelivery after unexpected crashes

The project includes application source code, Kubernetes deployment configurations, automated experiment scripts and experimental results.