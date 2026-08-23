((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    function url(mid, path) { return "mm://" + mid + ":cur" + path }
    function requestIdOf(value) { return value && typeof value.request_id === "string" && value.request_id.length <= 128 ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function normalizeTrashPath(value) {
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid trash path")
        const parts = value.split("/").filter(Boolean)
        if (parts.length !== 2 || parts[0] !== ".lifedrive-trash") throw new Error("invalid trash path")
        try { if (decodeURIComponent(parts[1]).charAt(0) !== "/") throw new Error("invalid trash path") } catch (_) { throw new Error("invalid trash path") }
        return "/" + parts.join("/")
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    let authSid = "", driveMid = ""
    try {
        const trashPath = normalizeTrashPath(safeRequest.trash_path)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "delete", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        lapi.FilesStat(authSid, url(driveMid, trashPath))
        lapi.FilesRm(authSid, url(driveMid, trashPath), true, false)
        const version = lapi.MMBackup(authSid, driveMid, "")
        return response(true, requestId, { drive_mid: driveMid, version: version, trash_path: trashPath, purged: true }, null)
    } catch (error) {
        if (authSid && driveMid) { try { lapi.MMRestore(authSid, driveMid, "last") } catch (_) {} }
        return response(false, requestId, null, { code: "lifedrive.object.purge_failed", message_key: "error.object.purge_failed", retryable: true })
    }
})(request, args)
