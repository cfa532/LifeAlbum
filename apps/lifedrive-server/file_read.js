((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const MAX_RANGE = 524288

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
    const start = Number(safeRequest.start || 0)
    const count = Math.min(MAX_RANGE, Number(safeRequest.count || MAX_RANGE))
    let fileSid = ""

    if (!Number.isInteger(start) || start < 0 || !Number.isInteger(count) || count <= 0) return response(false, requestId, null, { code: "lifedrive.request.invalid_range", message_key: "error.request.invalid_range", retryable: false })

    try {
        const path = normalizePath(safeRequest.path || safeRequest.object_id)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "view", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened

        fileSid = lapi.MMOpenUrl("", mimeiUrl(opened.data.drive_mid, "last", path))
        const size = Number(lapi.MFGetSize(fileSid))
        const bytes = lapi.MFGetData(fileSid, start, count)
        return response(true, requestId, { object_id: path, path: path, start: start, count: bytes.length, eof: start + bytes.length >= size, plaintext_size: size, bytes: bytes }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.file.read_failed", message_key: "error.file.read_failed", retryable: true })
    } finally { closeFile(fileSid) }
})(request, args)
