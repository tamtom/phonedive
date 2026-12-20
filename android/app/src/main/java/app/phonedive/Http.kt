package app.phonedive

import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import java.net.Proxy
import java.util.concurrent.TimeUnit

/**
 * Shared OkHttp 5.5.1 connection pools.
 * Keeping warm TLS / HTTP2 sockets eliminates 200-400ms of handshake latency on every agent turn.
 */
object Http {
    val cloud: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS) // Streaming SSE / WebSockets manage their own deadlines.
            .writeTimeout(15, TimeUnit.SECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .connectionPool(ConnectionPool(6, 5, TimeUnit.MINUTES))
            .retryOnConnectionFailure(true)
            .build()
    }

    /** Direct local client for 127.0.0.1 bridge / local servers (no system proxy). */
    val local: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .proxy(Proxy.NO_PROXY)
            .connectionPool(ConnectionPool(2, 10, TimeUnit.SECONDS))
            .retryOnConnectionFailure(false)
            .build()
    }

    /** Short-timeout client for OAuth token exchange, JWKS verification, and model listing. */
    val auth: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
    }
}
