((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"
    const RESERVED_ROOT = ".lifedrive-trash"

    function url(mid, path) { return "mm://" + mid + ":cur" + path }
    function requestIdOf(value) { return value && typeof value.request_id === "string" && value.request_id.length <= 128 ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function normalizePath(value, allowRoot) {
        if (allowRoot && (value === undefined || value === null || value === "" || value === "root" || value === "/")) return "/"
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (!parts.length || parts[0] === RESERVED_ROOT || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }
    function cleanName(value) {
        if (typeof value !== "string") return ""
        const name = value.trim().slice(0, 255)
        return !name || name === "." || name === ".." || name === RESERVED_ROOT || name.indexOf("/") >= 0 || name.indexOf("\\") >= 0 || name.indexOf("\0") >= 0 ? "" : name
    }
    function join(parent, name) { return (parent === "/" ? "" : parent) + "/" + name }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    let authSid = "", driveMid = ""

    try {
        const sourcePath = normalizePath(safeRequest.source_path, false)
        const destinationParent = normalizePath(safeRequest.destination_parent, true)
        const name = cleanName(safeRequest.name || sourcePath.slice(sourcePath.lastIndexOf("/") + 1))
        if (!name) throw new Error("invalid name")
        const destinationPath = join(destinationParent, name)
        if (destinationPath === sourcePath) return response(true, requestId, { source_path: sourcePath, destination_path: destinationPath, changed: false }, null)
        if (destinationParent === sourcePath || destinationParent.indexOf(sourcePath + "/") === 0) return response(false, requestId, null, { code: "lifedrive.folder.cycle", message_key: "error.folder.cycle", retryable: false })

        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        lapi.FilesStat(authSid, url(driveMid, sourcePath))
        lapi.FilesStat(authSid, url(driveMid, destinationParent))
        try {
            lapi.FilesStat(authSid, url(driveMid, destinationPath))
            return response(false, requestId, null, { code: "lifedrive.file.already_exists", message_key: "error.file.already_exists", retryable: false, details: { path: destinationPath } })
        } catch (_) {}
        lapi.FilesMv(authSid, url(driveMid, sourcePath), url(driveMid, destinationPath), false)
        const version = lapi.MMBackup(authSid, driveMid, "")
        return response(true, requestId, { drive_mid: driveMid, version: version, source_path: sourcePath, destination_path: destinationPath, changed: true }, null)
    } catch (error) {
        if (authSid && driveMid) { try { lapi.MMRestore(authSid, driveMid, "last") } catch (_) {} }
        return response(false, requestId, null, { code: "lifedrive.object.move_failed", message_key: "error.object.move_failed", retryable: true })
    }
})(request, args)
