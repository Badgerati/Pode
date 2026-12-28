using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Reflection;
using System.Runtime.Versioning;
using System.Threading.Tasks;
using System.Threading;
using System.Text;
using System.IO.Compression;
using Pode.Protocols.Common.Contexts;
using Pode.Utilities.Logging;
using Pode.Protocols.Common.Requests;

namespace Pode.Utilities
{
    public static class PodeHelpers
    {
        public static readonly string[] HTTP_METHODS = new string[] { "CONNECT", "DELETE", "GET", "HEAD", "MERGE", "OPTIONS", "PATCH", "POST", "PUT", "TRACE" };
        public const string WEB_SOCKET_MAGIC_KEY = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
        public readonly static char[] NEW_LINE_ARRAY = new char[] { '\r', '\n' };
        public readonly static char[] SPACE_ARRAY = new char[] { ' ' };
        public readonly static char[] COMMA_ARRAY = new char[] { ',' };
        public readonly static UTF8Encoding Encoding = new UTF8Encoding();
        public const string NEW_LINE = "\r\n";
        public const string NEW_LINE_UNIX = "\n";
        public const int BYTE_SIZE = sizeof(byte);
        public const byte NEW_LINE_BYTE = 10;
        public const byte CARRIAGE_RETURN_BYTE = 13;
        public const byte DASH_BYTE = 45;
        public const byte PERIOD_BYTE = 46;
        public const int MAX_BUFFER_SIZE = 16384;

        private static string _dotnet_version = string.Empty;
        private static bool _is_net_framework = false;
        public static bool IsNetFramework
        {
            get
            {
                if (string.IsNullOrWhiteSpace(_dotnet_version))
                {
                    _dotnet_version = Assembly.GetEntryAssembly()?.GetCustomAttribute<TargetFrameworkAttribute>()?.FrameworkName ?? "Framework";
                    _is_net_framework = _dotnet_version.Equals("Framework", StringComparison.InvariantCultureIgnoreCase);
                }

                return _is_net_framework;
            }
        }

        public static IPodeLogger Logger { get; private set; }

        public static void SetLogger(IPodeLogger logger)
        {
            Logger = logger;
        }

        public static void WriteException(Exception ex, PodeLogLevel level = PodeLogLevel.Error, IPodeContext context = default)
        {
            // do nothing if no exception, or no logger
            if (ex == default(Exception) || Logger == default(IPodeLogger))
            {
                return;
            }

            // add the exception to the logger
            Logger.AddException(ex, context?.ID, level);
            if (ex.InnerException != null)
            {
                Logger.AddException(ex.InnerException, context?.ID, level);
            }
        }

        public static void HandleAggregateException(AggregateException aex, PodeLogLevel level = PodeLogLevel.Error, IPodeContext context = default, bool handled = false)
        {
            // do nothing if no exception, or no logger
            if (aex == default(AggregateException) || Logger == default(IPodeLogger))
            {
                return;
            }

            try
            {
                // handle the exception, and ignore if it's an IO or OperationCanceled exception
                aex.Handle((ex) =>
                {
                    if (ex is IOException || ex is OperationCanceledException)
                    {
                        return true;
                    }

                    WriteException(ex, level, context);
                    return false;
                });
            }
            catch
            {
                // rethrow the exception if it wasn't handled
                if (!handled)
                {
                    throw;
                }
            }
        }

        public static void WriteErrorMessage(string message, PodeLogLevel level = PodeLogLevel.Error, IPodeContext context = default, PodeRequestExceptionKind kind = PodeRequestExceptionKind.Server)
        {
            // do nothing if no message, or no logger
            if (string.IsNullOrWhiteSpace(message) || Logger == default(IPodeLogger))
            {
                return;
            }

            // add the error message to the logger
            Logger.AddException(message, context?.ID, level, kind);
        }

        public static string NewGuid(int length = 16)
        {
            using (var rnd = RandomNumberGenerator.Create())
            {
                var bytes = new byte[length];
                rnd.GetBytes(bytes);
                return new Guid(bytes).ToString();
            }
        }

        public static async Task WriteTo(MemoryStream stream, byte[] array, int startIndex, int count, CancellationToken cancellationToken)
        {
            // Validate startIndex and count to avoid unnecessary work
            if (startIndex < 0 || startIndex > array.Length)
            {
                throw new ArgumentOutOfRangeException(nameof(startIndex));
            }

            if (count <= 0 || startIndex + count > array.Length)
            {
                count = array.Length - startIndex;
            }

            // Perform the asynchronous write operation
            if (count > 0)
            {
#if NETCOREAPP2_1_OR_GREATER
                await stream.WriteAsync(array.AsMemory(startIndex, count), cancellationToken).ConfigureAwait(false);
#else
                await stream.WriteAsync(array, startIndex, count, cancellationToken).ConfigureAwait(false);
#endif
            }
        }

        public static async Task CopyFileTo(FileStream fileStream, Stream stream, CancellationToken cancellationToken)
        {
            // need to use Task.Run as CopyToAsync is missing netstandard2.0
            await Task.Run(() =>
            {
                fileStream.CopyTo(stream);
            }, cancellationToken).ConfigureAwait(false);
        }

        public static byte[] Slice(byte[] array, int startIndex, int count = 0)
        {
            // Validate startIndex and adjust count if needed
            if (startIndex < 0 || startIndex > array.Length)
            {
                throw new ArgumentOutOfRangeException(nameof(startIndex));
            }

            // If count is zero or less, or exceeds the array bounds, adjust it
            if (count <= 0 || startIndex + count > array.Length)
            {
                count = array.Length - startIndex;
            }

            // If the count is zero, return an empty array
            if (count == 0)
            {
                return Array.Empty<byte>();
            }

            var newArray = new byte[count];
            Buffer.BlockCopy(array, startIndex * BYTE_SIZE, newArray, 0, count * BYTE_SIZE);
            return newArray;
        }

        public static byte[] Concat(byte[] array1, byte[] array2)
        {
            if (array1 == default(byte[]) || array1.Length == 0)
            {
                return array2;
            }

            if (array2 == default(byte[]) || array2.Length == 0)
            {
                return array1;
            }

            var newArray = new byte[array1.Length + array2.Length];
            Buffer.BlockCopy(array1, 0, newArray, 0, array1.Length * BYTE_SIZE);
            Buffer.BlockCopy(array2, 0, newArray, array1.Length * BYTE_SIZE, array2.Length * BYTE_SIZE);
            return newArray;
        }

        public static List<byte[]> ConvertToByteLines(byte[] bytes)
        {
            var lines = new List<byte[]>();
            var index = 0;
            int nextIndex;

            while ((nextIndex = Array.IndexOf(bytes, NEW_LINE_BYTE, index)) > 0)
            {
                lines.Add(Slice(bytes, index, (nextIndex - index) + 1));
                index = nextIndex + 1;
            }

            return lines;
        }

        public static T[] Subset<T>(T[] array, int startIndex, int endIndex)
        {
            var count = endIndex - startIndex;
            var newArray = new T[count];
            Array.Copy(array, startIndex, newArray, 0, count);
            return newArray;
        }

        public static List<T> Subset<T>(List<T> list, int startIndex, int endIndex)
        {
            return Subset(list.ToArray(), startIndex, endIndex).ToList<T>();
        }

        public static byte[] ConvertStreamToBytes(Stream stream)
        {
            // we need to copy the stream to a memory stream and then return the bytes
            using (var memory = new MemoryStream())
            {
                stream.CopyTo(memory);
                return memory.ToArray();
            }
        }

        public static string ConvertBytesToString(byte[] bytes, bool removeNewLines = false)
        {
            // return empty string if no bytes
            if (bytes == default(byte[]) || bytes.Length == 0)
            {
                return string.Empty;
            }

            // convert the bytes to a string
            var str = Encoding.GetString(bytes);

            // remove new lines if needed
            if (removeNewLines)
            {
                return str.Trim(NEW_LINE_ARRAY);
            }

            return str;
        }

        public static string ReadStreamToEnd(Stream stream, Encoding encoding = default)
        {
            // return empty string if no stream
            if (stream == default(Stream))
            {
                return string.Empty;
            }

            // set the encoding if not provided
            if (encoding == default(Encoding))
            {
                encoding = Encoding;
            }

            // read the stream to the end
            using (var reader = new StreamReader(stream, encoding))
            {
                return reader.ReadToEnd();
            }
        }

        // decompress bytes into either a gzip or deflate stream, and return the string
        public static string DecompressBytes(byte[] bytes, PodeCompressionType type, Encoding encoding = default)
        {
            using (var stream = CompressStream(new MemoryStream(bytes), type, CompressionMode.Decompress))
            {
                return ReadStreamToEnd(stream, encoding);
            }
        }

        // compress bytes into either a gzip or deflate stream, and return the bytes
        public static byte[] CompressString(string value, PodeCompressionType type, Encoding encoding = default)
        {
            // return empty bytes if no value
            if (string.IsNullOrEmpty(value))
            {
                return Array.Empty<byte>();
            }

            // set the encoding if not provided
            if (encoding == default)
            {
                encoding = Encoding;
            }

            var bytes = encoding.GetBytes(value);
            return CompressBytes(bytes, type);
        }

        public static byte[] CompressBytes(byte[] bytes, PodeCompressionType type)
        {
            using (var ms = new MemoryStream())
            {
                using (var stream = CompressStream(ms, type, CompressionMode.Compress))
                {
                    stream.Write(bytes, 0, bytes.Length);
                }

                ms.Position = 0;
                return ms.ToArray();
            }
        }

        // compress stream into either a gzip or deflate stream
        public static Stream CompressStream(Stream stream, PodeCompressionType type, CompressionMode mode)
        {
            var leaveOpen = mode == CompressionMode.Compress;

            switch (type)
            {
                case PodeCompressionType.Gzip:
                    return new GZipStream(stream, mode, leaveOpen);

                case PodeCompressionType.Deflate:
                    return new DeflateStream(stream, mode, leaveOpen);

                default:
                    return stream;
            }
        }

        public static FileInfo FileExists(FileSystemInfo file)
        {
            if (file == null || !(file is FileInfo fileInfo) || !fileInfo.Exists)
            {
                throw new FileNotFoundException($"File not found: {file?.FullName}");
            }

            return fileInfo;
        }

        // Convert only a freshly parsed JSON value. Reuse its arrays and reject ambiguous keys.
        public static object ConvertJsonKeysToCaseInsensitive(object value)
        {
            if (value is IDictionary fields)
            {
                var result = new Hashtable(fields.Count, StringComparer.OrdinalIgnoreCase);
                foreach (DictionaryEntry field in fields)
                {
                    result.Add(field.Key, ConvertJsonKeysToCaseInsensitive(field.Value));
                }

                return result;
            }

            if (value is object[] items)
            {
                for (int i = 0; i < items.Length; i++)
                {
                    items[i] = ConvertJsonKeysToCaseInsensitive(items[i]);
                }
            }

            return value;
        }

        public static string RemoveBOM(string value)
        {
            // return if no value
            if (string.IsNullOrEmpty(value))
            {
                return value;
            }

            // check for utf-16 BOM and remove if found
            if (value[0] == (char)0xFEFF)
            {
                return value.Substring(1);
            }

            // check for utf-8 BOM and remove if found
            if (value.Length > 2 && value[0] == (char)0xEF && value[1] == (char)0xBB && value[2] == (char)0xBF)
            {
                return value.Substring(3);
            }

            // no BOM found, return original value
            return value;
        }
    }
}