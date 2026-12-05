using Relay.Api.Ingest;

namespace Relay.Tests;

public sealed class PrLabelTests
{
    [Fact]
    public void Baslik_varsa_etikete_girer_yoksa_numara_kalir()
    {
        Assert.Equal("PR #12 · Ofis düzeni", GitHubWebhook.PrLabel("12", "Ofis düzeni "));
        Assert.Equal("PR #12", GitHubWebhook.PrLabel("12", null));
        Assert.Equal(120, GitHubWebhook.PrLabel("1", new string('a', 300)).Length - "PR #1 · ".Length);
    }
}
