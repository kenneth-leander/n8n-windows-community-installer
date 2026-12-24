// A small web server on a free port of this computer, for the tests. It answers as the table Answers says and remembers in
// Asked what it was asked for, with "HEAD " in front when only the headers were asked for. An address that is not in the table gives 404.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
public class WebStandIn
{
    public class Answer { public int Code; public string Type; public string Body; public int Wait; }
    private readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
    private readonly Dictionary<string, Answer> answers = new Dictionary<string, Answer>();
    private readonly List<string> asked = new List<string>();
    public readonly int Port;
    public WebStandIn()
    {
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        Thread t = new Thread(Run);
        t.IsBackground = true;
        t.Start();
    }
    public void Clear() { lock (answers) { answers.Clear(); asked.Clear(); } }
    public void Add(string path, int code, string type, string body, int waitSeconds)
    {
        lock (answers) { answers[path] = new Answer { Code = code, Type = type, Body = body, Wait = waitSeconds }; }
    }
    public string[] Asked { get { lock (answers) { return asked.ToArray(); } } }
    private void Run()
    {
        while (true)
        {
            TcpClient client = listener.AcceptTcpClient();
            Thread t = new Thread(delegate() { try { Serve(client); } catch (IOException) { } });
            t.IsBackground = true;
            t.Start();
        }
    }
    private void Serve(TcpClient client)
    {
        using (client)
        {
            NetworkStream stream = client.GetStream();
            StreamReader reader = new StreamReader(stream, Encoding.ASCII);
            string first = reader.ReadLine();
            if (first == null) { return; }
            string line = first;
            while (!string.IsNullOrEmpty(line)) { line = reader.ReadLine(); }
            string path = first.Split(' ')[1];
            bool onlyHead = first.StartsWith("HEAD ");
            Answer a;
            lock (answers)
            {
                asked.Add(onlyHead ? "HEAD " + path : path);
                if (!answers.TryGetValue(path, out a)) { a = new Answer { Code = 404, Type = "application/json", Body = "{\"message\":\"not found\"}" }; }
            }
            if (a.Wait > 0) { Thread.Sleep(a.Wait * 1000); }
            string reason = a.Code == 200 ? "OK" : a.Code == 403 ? "rate limit exceeded" : a.Code == 404 ? "Not Found" : a.Code == 429 ? "Too Many Requests" : "Internal Server Error";
            byte[] body = Encoding.UTF8.GetBytes(a.Body);
            byte[] head = Encoding.ASCII.GetBytes("HTTP/1.1 " + a.Code + " " + reason + "\r\nContent-Type: " + a.Type +
                "\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n");
            stream.Write(head, 0, head.Length);
            if (!onlyHead) { stream.Write(body, 0, body.Length); }
            stream.Flush();
        }
    }
}
