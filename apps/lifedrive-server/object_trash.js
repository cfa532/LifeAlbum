((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const DRIVE_WORK_ROOT = "/appDrive"
    const TRASH_ROOT = "/.lifedrive-trash"
    function committedUrl(mid, path) { return "mm://" + mid + ":last" + path }
    function workPath(path) { return DRIVE_WORK_ROOT + path }
    function requestIdOf(value) { return value && typeof value.request_id === "string" && value.request_id.length <= 128 ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function normalizePath(value) {
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (!parts.length || parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    let authSid = "", driveMid = ""
    try {
        const sourcePath = normalizePath(safeRequest.path || safeRequest.object_id)
        const trashPath = TRASH_ROOT + "/" + encodeURIComponent(sourcePath)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "delete", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        try { lapi.FilesMkdir(authSid, workPath(TRASH_ROOT), false) } catch (_) { lapi.FilesStat(authSid, workPath(TRASH_ROOT)) }
        lapi.FilesStat(authSid, workPath(sourcePath))
        try {
            lapi.FilesStat(authSid, workPath(trashPath))
            return response(false, requestId, null, { code: "lifedrive.trash.already_contains_path", message_key: "error.trash.already_contains_path", retryable: false, details: { path: sourcePath } })
        } catch (_) {}
        lapi.FilesMv(authSid, workPath(sourcePath), workPath(trashPath), false)
        const rootCid = lapi.FilesFlush(authSid, DRIVE_WORK_ROOT)
        const version = lapi.MFSetCid(authSid, driveMid, rootCid)
        lapi.FilesStat(authSid, committedUrl(driveMid, trashPath))
        return response(true, requestId, { drive_mid: driveMid, version: version, original_path: sourcePath, trash_path: trashPath }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.object.trash_failed", message_key: "error.object.trash_failed", retryable: true })
    }
})(request, args)
