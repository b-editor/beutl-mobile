// Writes the cross-implementation vectors in ios/BeutlMobileTests/RemoteControl/remote-control-vectors.json from
// the C# reference implementation (b-editor/beutl src/Beutl.RemoteControl). See README.md next to this file.
using System.Buffers.Text;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Beutl.RemoteControl;

static string B(byte[] v) => Base64Url.EncodeToString(v);

static ECDiffieHellman NewKey() => ECDiffieHellman.Create(ECCurve.NamedCurves.nistP256);

static JsonObject Describe(ECDiffieHellman key, bool pkcs8)
{
    var p = key.ExportParameters(true);
    var pub = RemotePublicKey.FromKey(key);
    var o = new JsonObject
    {
        ["privateKey"] = B(p.D!),
        ["publicKey"] = pub.Value,
        ["fingerprint"] = pub.Fingerprint,
    };
    if (pkcs8) o["pkcs8"] = B(key.ExportPkcs8PrivateKey());
    return o;
}

var flags = BindingFlags.NonPublic | BindingFlags.Static;
var handshake = typeof(RemoteHandshake);
var transcriptMethod = handshake.GetMethod("Transcript", flags)!;
var deriveMethod = handshake.GetMethod("Derive", flags)!;

var root = new JsonObject
{
    ["generator"] = "Beutl.RemoteControl at b-editor/beutl " + args[0],
    ["note"] = "Byte strings are unpadded base64url. Frames and messages are the exact text the C# implementation writes.",
};

// Keys and fingerprints.
var keys = new JsonArray();
for (int i = 0; i < 4; i++)
{
    using var k = NewKey();
    keys.Add(Describe(k, pkcs8: true));
}
root["keys"] = keys;

// Points the C# parser refuses.
using (var k = NewKey())
{
    var good = RemotePublicKey.FromKey(k);
    byte[] point = Base64Url.DecodeFromChars(good.Value);
    var invalid = new JsonArray();
    byte[] offCurve = (byte[])point.Clone(); offCurve[64] ^= 1;
    byte[] compressedTag = (byte[])point.Clone(); compressedTag[0] = 0x02;
    byte[] zero = new byte[65]; zero[0] = 0x04;
    byte[] tooBigX = (byte[])point.Clone(); for (int i = 1; i < 33; i++) tooBigX[i] = 0xff;
    foreach (var bad in new[] { offCurve, compressedTag, zero, tooBigX })
    {
        string text = B(bad);
        if (RemotePublicKey.TryParse(text, out _)) throw new Exception("expected invalid");
        invalid.Add(text);
    }
    invalid.Add(good.Value + "A");
    invalid.Add(good.Value[..86]);
    invalid.Add(good.Value.Replace(good.Value[10], good.Value[10] == '+' ? '-' : '+'));
    foreach (var text in invalid) if (RemotePublicKey.TryParse(text!.GetValue<string>(), out _)) throw new Exception("expected invalid " + text);
    root["invalidPublicKeys"] = invalid;
}

// A full handshake with fixed ephemerals and nonces.
using var clientStatic = NewKey();
using var hostStatic = NewKey();
var clientEphemeral = NewKey();
using var hostEphemeral = NewKey();
byte[] clientNonce = RandomNumberGenerator.GetBytes(32);
byte[] hostNonce = RandomNumberGenerator.GetBytes(32);

using var clientIdentity = RemoteIdentity.ImportPkcs8(clientStatic.ExportPkcs8PrivateKey());
using var hostIdentity = RemoteIdentity.ImportPkcs8(hostStatic.ExportPkcs8PrivateKey());
var clientEphemeralKey = RemotePublicKey.FromKey(clientEphemeral);
var hostEphemeralKey = RemotePublicKey.FromKey(hostEphemeral);

var hello = new RemoteHelloFrame(RemoteProtocol.WireVersion, clientIdentity.PublicKey.Value, hostIdentity.PublicKey.Value,
    clientEphemeralKey.Value, B(clientNonce));
var welcome = new RemoteWelcomeFrame(hostEphemeralKey.Value, B(hostNonce));
var state = new RemoteHandshake.ClientState(clientIdentity, hostIdentity.PublicKey, clientEphemeral, clientEphemeralKey, clientNonce);
RemoteCipher clientCipher = RemoteHandshake.CompleteClient(state, welcome);

byte[] Agree(ECDiffieHellman own, ECDiffieHellman other) => own.DeriveRawSecretAgreement(other.PublicKey);
byte[] ee = Agree(clientEphemeral, hostEphemeral);
byte[] es = Agree(clientEphemeral, hostStatic);
byte[] se = Agree(clientStatic, hostEphemeral);
if (!ee.AsSpan().SequenceEqual(Agree(hostEphemeral, clientEphemeral))) throw new Exception("ee");
byte[] transcript = (byte[])transcriptMethod.Invoke(null, [clientIdentity.PublicKey, hostIdentity.PublicKey, clientEphemeralKey, hostEphemeralKey, clientNonce, hostNonce])!;
byte[] okm = HKDF.DeriveKey(HashAlgorithmName.SHA256, [.. ee, .. es, .. se], 64, transcript, Encoding.UTF8.GetBytes("beutl-remote/1 keys"));
var hostCipher = (RemoteCipher)deriveMethod.Invoke(null, [transcript, (byte[])ee.Clone(), (byte[])es.Clone(), (byte[])se.Clone(), true])!;

JsonArray SealAll(RemoteCipher sender, RemoteCipher receiver, RemoteSessionMessage[] messages)
{
    var list = new JsonArray();
    foreach (var m in messages)
    {
        var frame = sender.Seal(m);
        var opened = receiver.Open(frame);
        if (JsonSerializer.Serialize(opened, RemoteJson.Options) != JsonSerializer.Serialize(m, RemoteJson.Options)) throw new Exception("roundtrip");
        list.Add(new JsonObject
        {
            ["message"] = JsonSerializer.Serialize<RemoteSessionMessage>(m, RemoteJson.Options),
            ["frame"] = JsonSerializer.Serialize<RemoteFrame>(frame, RemoteJson.Options),
        });
    }
    return list;
}

JsonElement Body(string json) => JsonDocument.Parse(json).RootElement.Clone();

var clientMessages = new RemoteSessionMessage[]
{
    new RemoteOpenMessage(),
    new RemoteDataMessage(1, 0, Body("""{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"minProtocolVersion":1,"capabilities":["threads"],"client":{"name":"Beutl for iOS","version":"1.0"}}}""")),
    new RemoteAckMessage(1),
    new RemoteOpenMessage(new RemoteResume("c2Vzc2lvbi1pZC0xMjM0NQ", 41)),
};
var hostMessages = new RemoteSessionMessage[]
{
    new RemoteOpenedMessage("c2Vzc2lvbi1pZC0xMjM0NQ", false, 0),
    new RemoteDataMessage(1, 1, Body("""{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"capabilities":["threads"],"host":{"name":"Beutl","version":"2.0.0"}}}""")),
    new RemoteCloseMessage("revoked"),
};

root["handshake"] = new JsonObject
{
    ["clientStatic"] = Describe(clientStatic, pkcs8: false),
    ["hostStatic"] = Describe(hostStatic, pkcs8: false),
    ["clientEphemeral"] = Describe(clientEphemeral, pkcs8: false),
    ["hostEphemeral"] = Describe(hostEphemeral, pkcs8: false),
    ["clientNonce"] = B(clientNonce),
    ["hostNonce"] = B(hostNonce),
    ["hello"] = JsonSerializer.Serialize<RemoteFrame>(hello, RemoteJson.Options),
    ["welcome"] = JsonSerializer.Serialize<RemoteFrame>(welcome, RemoteJson.Options),
    ["ee"] = B(ee),
    ["es"] = B(es),
    ["se"] = B(se),
    ["transcript"] = B(transcript),
    ["keys"] = B(okm),
    ["clientToHost"] = SealAll(clientCipher, hostCipher, clientMessages),
    ["hostToClient"] = SealAll(hostCipher, clientCipher, hostMessages),
};

Console.WriteLine(root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
