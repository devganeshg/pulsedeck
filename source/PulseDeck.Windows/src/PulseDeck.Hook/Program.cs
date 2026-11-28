using PulseDeck.Core;

// Short-lived helper invoked by Claude Code hooks. Prints nothing and always exits 0.
HookRunner.Run(args, Console.OpenStandardInput(), DateTimeOffset.UtcNow, ProductIdentity.DefaultStateDirectory,
    HookRunner.HostFromEnvironment(Environment.GetEnvironmentVariable));
return 0;
