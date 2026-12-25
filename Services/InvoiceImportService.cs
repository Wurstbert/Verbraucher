namespace Verbraucher.Services;

/// <summary>
/// Lädt Rechnungen im Hintergrund herunter und liest sie ein. Läuft unabhängig
/// von der Browserverbindung weiter, wenn das Handy den Bildschirm ausschaltet.
/// </summary>
public class InvoiceImportService(PdfService pdfService, ILogger<InvoiceImportService> logger)
{
    private const string InvoiceDirectory = "/home/wursti/Public/RawInvoices";

    private static readonly HttpClient client = CreateClient();

    private readonly Dictionary<Guid, Task> imports = new();

    public void Start(Guid invoiceId, string url)
    {
        lock (imports)
        {
            if (!imports.TryGetValue(invoiceId, out var import) || import.IsCompleted)
            {
                imports[invoiceId] = Task.Run(() => Import(invoiceId, url));
            }
        }
    }

    public Task? Find(Guid invoiceId)
    {
        lock (imports)
        {
            return imports.GetValueOrDefault(invoiceId);
        }
    }

    private async Task Import(Guid invoiceId, string url)
    {
        string fileNamePdf = $"{InvoiceDirectory}/{invoiceId}.pdf";
        string fileNameHtml = $"{InvoiceDirectory}/{invoiceId}.html";

        try
        {
            if (!File.Exists(fileNamePdf))
            {
                // Aufruf der Landeseite vortäuschen, um PDF-Erstellung anzustoßen
                for (int i = 1; i <= 5; i++)
                {
                    await Download(url, fileNameHtml);
                    await Task.Delay(i * 2000);
                }

                await Download(url.Replace("id", "pdf"), fileNamePdf);
            }

            pdfService.Parse(fileNamePdf);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Rechnung {Url} konnte nicht eingelesen werden", url);

            // Sonst würde der nächste Versuch das fehlerhafte PDF wiederverwenden
            File.Delete(fileNamePdf);
        }
    }

    private static async Task Download(string url, string fileName)
    {
        await File.WriteAllBytesAsync(fileName, await client.GetByteArrayAsync(url));
    }

    private static HttpClient CreateClient()
    {
        var client = new HttpClient();
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0");
        client.DefaultRequestHeaders.Accept.ParseAdd("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8");
        client.DefaultRequestHeaders.AcceptLanguage.ParseAdd("de,en-US;q=0.7,en;q=0.3");
        client.DefaultRequestHeaders.Add("Sec-Fetch-User", "?1");
        client.DefaultRequestHeaders.Add("Sec-Fetch-Dest", "document");
        client.DefaultRequestHeaders.Add("Sec-Fetch-Mode", "navigate");
        client.DefaultRequestHeaders.Add("Sec-Fetch-Site", "none");
        return client;
    }
}
