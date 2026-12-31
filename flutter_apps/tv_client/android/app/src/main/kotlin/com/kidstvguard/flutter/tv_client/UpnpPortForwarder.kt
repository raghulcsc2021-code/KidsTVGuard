package com.kidstvguard.flutter.tv_client

import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.URL

data class PortForwardResult(
    val upnpMapped: Boolean,
    val publicIp: String,
    val externalPort: Int,
    val message: String
)

object UpnpPortForwarder {

    fun setupPortForward(localIp: String, port: Int): PortForwardResult {
        var controlUrl: String? = null
        var serviceType = "urn:schemas-upnp-org:service:WANIPConnection:1"

        try {
            val ssdpReq = (
                "M-SEARCH * HTTP/1.1\r\n" +
                    "HOST: 239.255.255.250:1900\r\n" +
                    "MAN: \"ssdp:discover\"\r\n" +
                    "MX: 2\r\n" +
                    "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
                ).toByteArray(Charsets.UTF_8)

            val socket = DatagramSocket()
            socket.soTimeout = 2500
            val packet = DatagramPacket(
                ssdpReq,
                ssdpReq.size,
                InetAddress.getByName("239.255.255.250"),
                1900
            )
            socket.send(packet)

            val buf = ByteArray(2048)
            val respPacket = DatagramPacket(buf, buf.size)
            socket.receive(respPacket)
            socket.close()

            val respText = String(respPacket.data, 0, respPacket.length, Charsets.UTF_8)
            val locationLine = respText.lines().firstOrNull {
                it.trim().startsWith("LOCATION:", ignoreCase = true)
            }
            val locationUrl = locationLine?.substringAfter(":")?.trim()
            if (!locationUrl.isNullOrBlank()) {
                val parsed = parseControlUrl(locationUrl)
                if (parsed != null) {
                    controlUrl = parsed.first
                    serviceType = parsed.second
                }
            }
        } catch (_: Exception) {
        }

        var mapped = false
        var externalIp = ""

        if (controlUrl != null && localIp != "0.0.0.0") {
            mapped = sendAddPortMapping(controlUrl, serviceType, localIp, port)
            externalIp = sendGetExternalIp(controlUrl, serviceType)
        }

        if (externalIp.isBlank()) {
            externalIp = fetchPublicIpFallback()
        }

        val msg = when {
            mapped && externalIp.isNotBlank() ->
                "UPnP Port Forward active: http://$externalIp:$port"
            externalIp.isNotBlank() ->
                "Manual router port-forward TCP $port -> $localIp:$port (Public IP: $externalIp)"
            else ->
                "Router UPnP unavailable; forward TCP $port -> $localIp:$port in router settings"
        }

        return PortForwardResult(
            upnpMapped = mapped,
            publicIp = externalIp,
            externalPort = port,
            message = msg
        )
    }

    private fun parseControlUrl(locationUrl: String): Pair<String, String>? {
        return try {
            val url = URL(locationUrl)
            val conn = url.openConnection() as HttpURLConnection
            conn.connectTimeout = 2500
            conn.readTimeout = 2500
            val xml = conn.inputStream.bufferedReader().readText()
            conn.disconnect()

            val candidates = listOf(
                "urn:schemas-upnp-org:service:WANIPConnection:1",
                "urn:schemas-upnp-org:service:WANPPPConnection:1",
                "urn:schemas-upnp-org:service:WANIPConnection:2"
            )
            for (svc in candidates) {
                val idx = xml.indexOf(svc)
                if (idx != -1) {
                    val after = xml.substring(idx)
                    val ctrlStart = after.indexOf("<controlURL>")
                    val ctrlEnd = after.indexOf("</controlURL>")
                    if (ctrlStart != -1 && ctrlEnd > ctrlStart) {
                        val rel = after.substring(ctrlStart + 12, ctrlEnd).trim()
                        val full = URL(url, rel).toString()
                        return full to svc
                    }
                }
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun sendAddPortMapping(
        controlUrl: String,
        serviceType: String,
        localIp: String,
        port: Int
    ): Boolean {
        val soap = """<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:AddPortMapping xmlns:u="$serviceType">
      <NewRemoteHost></NewRemoteHost>
      <NewExternalPort>$port</NewExternalPort>
      <NewProtocol>TCP</NewProtocol>
      <NewInternalPort>$port</NewInternalPort>
      <NewInternalClient>$localIp</NewInternalClient>
      <NewEnabled>1</NewEnabled>
      <NewPortMappingDescription>KidsTVGuard</NewPortMappingDescription>
      <NewLeaseDuration>0</NewLeaseDuration>
    </u:AddPortMapping>
  </s:Body>
</s:Envelope>"""
        return try {
            val conn = (URL(controlUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 2500
                readTimeout = 2500
                setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
                setRequestProperty("SOAPAction", "\"$serviceType#AddPortMapping\"")
            }
            conn.outputStream.use { it.write(soap.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            conn.disconnect()
            code in 200..299
        } catch (_: Exception) {
            false
        }
    }

    private fun sendGetExternalIp(controlUrl: String, serviceType: String): String {
        val soap = """<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:GetExternalIPAddress xmlns:u="$serviceType"/>
  </s:Body>
</s:Envelope>"""
        return try {
            val conn = (URL(controlUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = 2500
                readTimeout = 2500
                setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
                setRequestProperty("SOAPAction", "\"$serviceType#GetExternalIPAddress\"")
            }
            conn.outputStream.use { it.write(soap.toByteArray(Charsets.UTF_8)) }
            val body = conn.inputStream.bufferedReader().readText()
            conn.disconnect()
            val s = body.indexOf("<NewExternalIPAddress>")
            val e = body.indexOf("</NewExternalIPAddress>")
            if (s != -1 && e > s) body.substring(s + 22, e).trim() else ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun fetchPublicIpFallback(): String {
        val stunIp = queryStunPublicIp()
        if (stunIp.isNotBlank()) return stunIp
        return try {
            val conn = (URL("https://api.ipify.org").openConnection() as HttpURLConnection).apply {
                connectTimeout = 2500
                readTimeout = 2500
            }
            val ip = BufferedReader(InputStreamReader(conn.inputStream)).readLine()?.trim() ?: ""
            conn.disconnect()
            ip
        } catch (_: Exception) {
            ""
        }
    }

    private fun queryStunPublicIp(): String {
        return try {
            val socket = DatagramSocket().apply { soTimeout = 2500 }
            // Classic STUN Binding Request (RFC 5389)
            val req = ByteArray(20)
            req[0] = 0x00; req[1] = 0x01 // Binding Request
            req[2] = 0x00; req[3] = 0x00 // Length 0
            req[4] = 0x21; req[5] = 0x12; req[6] = 0xA4.toByte(); req[7] = 0x42 // Magic Cookie
            for (i in 8 until 20) req[i] = (i * 17).toByte()

            val addr = InetAddress.getByName("stun.l.google.com")
            socket.send(DatagramPacket(req, req.size, addr, 19302))

            val buf = ByteArray(256)
            val resp = DatagramPacket(buf, buf.size)
            socket.receive(resp)
            socket.close()

            val data = resp.data
            val len = resp.length
            var idx = 20
            while (idx + 4 <= len) {
                val attrType = ((data[idx].toInt() and 0xFF) shl 8) or (data[idx + 1].toInt() and 0xFF)
                val attrLen = ((data[idx + 2].toInt() and 0xFF) shl 8) or (data[idx + 3].toInt() and 0xFF)
                idx += 4
                if (idx + attrLen > len) break
                // XOR-MAPPED-ADDRESS (0x0020) or MAPPED-ADDRESS (0x0001)
                if ((attrType == 0x0020 || attrType == 0x0001) && attrLen >= 8 && data[idx + 1].toInt() == 0x01) {
                    val b0 = data[idx + 4].toInt() and 0xFF
                    val b1 = data[idx + 5].toInt() and 0xFF
                    val b2 = data[idx + 6].toInt() and 0xFF
                    val b3 = data[idx + 7].toInt() and 0xFF
                    return if (attrType == 0x0020) {
                        "${b0 xor 0x21}.${b1 xor 0x12}.${b2 xor 0xA4}.${b3 xor 0x42}"
                    } else {
                        "$b0.$b1.$b2.$b3"
                    }
                }
                idx += attrLen
            }
            ""
        } catch (_: Exception) {
            ""
        }
    }
}
