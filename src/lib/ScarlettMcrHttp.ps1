function Invoke-ScarlettMcrRequest(
    [ValidateSet('auto-enroll', 'enroll')][string]$Route,
    [hashtable]$Headers = @{},
    [int]$TimeoutMs = 12000
) {
    if (-not ('Kerma.ScarlettMcrTls' -as [type])) {
        # A compiled delegate works on TLS callback threads that have no PowerShell runspace.
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace Kerma {
    public static class ScarlettMcrTls {
        private const string Pin = "7ECA34DE220AAFF953FB6635332BC8A1A6FE1254293CC50DE8B07B112C69D771";

        public static void Configure(HttpWebRequest request) {
            request.ServerCertificateValidationCallback = Validate;
        }

        public static bool Validate(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
            if (certificate == null || (errors & ~SslPolicyErrors.RemoteCertificateChainErrors) != SslPolicyErrors.None) {
                return false;
            }
            using (var leaf = new X509Certificate2(certificate))
            using (var sha256 = SHA256.Create()) {
                DateTime now = DateTime.UtcNow;
                return now >= leaf.NotBefore.ToUniversalTime() &&
                       now <= leaf.NotAfter.ToUniversalTime() &&
                       String.Equals(BitConverter.ToString(sha256.ComputeHash(leaf.RawData)).Replace("-", ""), Pin,
                                     StringComparison.Ordinal);
            }
        }
    }
}
'@
    }

    $request = [Net.WebRequest]::CreateHttp("https://192.168.3.254/api/scarlett/$Route")
    [Kerma.ScarlettMcrTls]::Configure($request)
    $request.Method = 'POST'
    $request.AllowAutoRedirect = $false
    $request.Proxy = $null
    $request.KeepAlive = $false
    $request.Timeout = $TimeoutMs
    $request.ReadWriteTimeout = $TimeoutMs
    $request.ContentLength = 0
    $request.Accept = 'application/json'
    foreach ($name in $Headers.Keys) { $request.Headers[$name] = [string]$Headers[$name] }

    try {
        $response = $request.GetResponse()
    } catch [Net.WebException] {
        $response = $_.Exception.Response
        if (-not $response) { throw }
    }
    try {
        $code = [int]$response.StatusCode
        $body = $null
        if ($code -ge 200 -and $code -lt 300) {
            $reader = [IO.StreamReader]::new($response.GetResponseStream())
            try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
        return @{ Code = $code; Body = $body }
    } finally { $response.Dispose() }
}
