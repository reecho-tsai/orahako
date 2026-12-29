import SwiftUI
import Capacitor
import WebKit

private let orahakoHostBridgeScript = #"""
(() => {
  if (globalThis.__ORAHAKO_NATIVE_HOST__) return
  const plugin = (name) => {
    const value = globalThis.Capacitor?.Plugins?.[name]
    if (!value) throw new Error(`Capacitor plugin ${name} is not available`)
    return value
  }
  const native = () => plugin("OrahakoNative")
  const app = () => plugin("App")
  const device = () => plugin("Device")
  const formDataEntries = async (form) => {
    const entries = []
    for (const [key, value] of form.entries()) {
      if (typeof value === "string") {
        entries.push({ type: "string", key, value })
      } else {
        const bytes = new Uint8Array(await value.arrayBuffer())
        let binary = ""
        for (let i = 0; i < bytes.length; i += 0x8000) {
          binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000))
        }
        entries.push({
          type: "base64File",
          key,
          value: btoa(binary),
          fileName: value.name || "file",
          contentType: value.type || "application/octet-stream"
        })
      }
    }
    return entries
  }
  const request = async (req) => {
    const headers = { ...(req.headers || {}) }
    const body = req.body
    const isFormData = typeof FormData !== "undefined" && body instanceof FormData
    const options = {
      method: req.method,
      url: req.url,
      headers,
      responseType: req.responseType || "text",
      connectTimeout: req.connectTimeout || 30000,
      readTimeout: req.readTimeout || 30000,
      disableRedirects: req.followRedirects === false
    }
    if (isFormData) {
      options.dataType = "formData"
      options.data = await formDataEntries(body)
      options.headers["Content-Type"] = "multipart/form-data"
    } else if (body !== undefined) {
      options.data = body
    }
    const response = await plugin("CapacitorHttp").request(options)
    const normalized = {}
    for (const [key, value] of Object.entries(response.headers || {})) {
      normalized[key.toLowerCase()] = Array.isArray(value) ? value.join(", ") : String(value)
    }
    return { status: response.status, url: response.url || req.url, headers: normalized, data: response.data }
  }
  const noOpHandle = { remove: async () => {} }
  globalThis.__ORAHAKO_NATIVE_HOST__ = {
    platform: "ios",
    isNative: true,
    platformLabel: "iOS",
    capabilities: {
      getSupportedAbis: () => native().getSupportedAbis(),
      describe: () => native().describe(),
      acquire: (options) => native().acquire(options),
      release: (options) => native().release(options),
      invoke: (options) => native().invoke(options),
      addEventListener: (listener) => native().addListener("capabilityEvent", listener)
    },
    http: {
      request,
      clearNativeCookies: async () => { await plugin("CapacitorCookies").clearAllCookies() }
    },
    app: {
      getInfo: () => app().getInfo(),
      getLaunchUrl: () => app().getLaunchUrl(),
      onUrlOpen: (listener) => app().addListener("appUrlOpen", listener),
      onBackButton: async () => noOpHandle,
      onStateChange: (listener) => app().addListener("appStateChange", listener),
      exitApp: async () => {}
    },
    device: { getInfo: () => device().getInfo() }
  }
})()
"""#

public final class OrahakoBridgeViewController: CAPBridgeViewController {
    override public func webViewConfiguration(for instanceConfiguration: InstanceConfiguration) -> WKWebViewConfiguration {
        let configuration = super.webViewConfiguration(for: instanceConfiguration)
        let script = WKUserScript(
            source: orahakoHostBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        configuration.userContentController.addUserScript(script)
        return configuration
    }

    override public func capacitorDidLoad() {
        super.capacitorDidLoad()
        bridge?.registerPluginInstance(OrahakoNativePlugin())
    }
}

public struct CapacitorView: UIViewControllerRepresentable {
    public func makeUIViewController(context: Context) -> OrahakoBridgeViewController {
        OrahakoBridgeViewController()
    }

    public func updateUIViewController(_ vc: OrahakoBridgeViewController, context: Context) {}
}
