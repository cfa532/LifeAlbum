((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"

    function requestIdOf(value) {
        return value && typeof value.request_id === "string" && value.request_id.length <= 128
            ? value.request_id
            : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }
        if (success) result.data = data
        else result.error = error
        return result
    }

    function cleanName(value) {
        if (typeof value !== "string") return ""
        const name = value.trim().slice(0, 255)
        if (!name || name === "." || name === ".." || name === ".lifedrive-trash" || name.indexOf("/") >= 0 || name.indexOf("\\") >= 0 || name.indexOf("\0") >= 0) return ""
        return name
    }

    function normalizeDirectory(value) {
        if (value === undefined || value === null || value === "" || value === "root") return "/"
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }

    function joinPath(parent, name) {
        return (parent === "/" ? "" : parent) + "/" + name
    }

    function closeFile(handle) {
        if (!handle) return
        try { if (typeof lapi.MFClose === "function") lapi.MFClose(handle); else lapi.MMClose(handle) } catch (_) {}
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const name = cleanName(safeRequest.name)
    const declaredSize = Number(safeRequest.size)
    let uploadId = ""

    if (!name || !Number.isFinite(declaredSize) || declaredSize < 0) {
        return response(false, requestId, null, { code: "lifedrive.request.invalid_upload", message_key: "error.request.invalid_upload", retryable: false })
    }

    try {
        const parentPath = normalizeDirectory(safeRequest.parent_path)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) {
            return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        }

        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened

        const authSid = lapi.BELoginAsAuthor()
        uploadId = lapi.MFOpenTempFile(authSid)
        const result = response(true, requestId, {
            upload_id: uploadId,
            drive_mid: opened.data.drive_mid,
            parent_path: parentPath,
            target_path: joinPath(parentPath, name),
            chunk_size: 524288,
            expires_in_seconds: 1800
        }, null)
        uploadId = ""
        return result
    } catch (error) {
        closeFile(uploadId)
        return response(false, requestId, null, { code: "lifedrive.upload.begin_failed", message_key: "error.upload.begin_failed", retryable: true })
    }
})(request, args)
