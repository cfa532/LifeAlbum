((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"

    function mimeiUrl(mid, version, path) { return "mm://" + mid + ":" + version + (path.charAt(0) === "/" ? path : "/" + path) }
    function requestIdOf(value) { return value && typeof value.request_id === "string" ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function closeFile(handle) { if (handle) { try { if (typeof lapi.MFClose === "function") lapi.MFClose(handle); else lapi.MMClose(handle) } catch (_) {} } }
    function normalizePath(value) {
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (!parts.length || parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    let fileSid = ""

    try {
        const path = normalizePath(safeRequest.path || safeRequest.object_id)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "view", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened

        fileSid = lapi.MMOpenUrl("", mimeiUrl(opened.data.drive_mid, "last", path))
        const stat = lapi.MFStat(fileSid)
        const size = Number(lapi.MFGetSize(fileSid))
        const mimeType = typeof lapi.MFGetMimeType === "function" ? lapi.MFGetMimeType(fileSid) : "application/octet-stream"
        return response(true, requestId, { path: path, object_id: path, drive_mid: opened.data.drive_mid, stat: stat, plaintext_size: size, media_type: mimeType, supports_ranges: true }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.file.not_found", message_key: "error.file.not_found", retryable: false })
    } finally { closeFile(fileSid) }
})(request, args)
