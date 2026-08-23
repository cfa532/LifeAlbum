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
    function normalizeDirectory(value) {
        if (value === undefined || value === null || value === "" || value === "root" || value === "/") return "/"
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (!parts.length || parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }
    function cleanName(value) {
        if (typeof value !== "string") return ""
        const name = value.trim().slice(0, 255)
        return !name || name === "." || name === ".." || name === ".lifedrive-trash" || name.indexOf("/") >= 0 || name.indexOf("\\") >= 0 || name.indexOf("\0") >= 0 ? "" : name
    }
    function normalizeTrashPath(value) {
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid trash path")
        const parts = value.split("/").filter(Boolean)
        if (parts.length !== 2 || parts[0] !== ".lifedrive-trash") throw new Error("invalid trash path")
        return "/" + parts.join("/")
    }
    function join(parent, name) { return (parent === "/" ? "" : parent) + "/" + name }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    let authSid = "", driveMid = ""
    try {
        const trashPath = normalizeTrashPath(safeRequest.trash_path)
        const encoded = trashPath.slice(TRASH_ROOT.length + 1)
        const originalPath = decodeURIComponent(encoded)
        const destinationParent = normalizeDirectory(safeRequest.destination_parent === undefined ? originalPath.slice(0, originalPath.lastIndexOf("/")) || "/" : safeRequest.destination_parent)
        const name = cleanName(safeRequest.name || originalPath.slice(originalPath.lastIndexOf("/") + 1))
        if (!name) throw new Error("invalid name")
        const destinationPath = join(destinationParent, name)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened
        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        lapi.FilesStat(authSid, workPath(trashPath))
        lapi.FilesStat(authSid, workPath(destinationParent))
        try {
            lapi.FilesStat(authSid, workPath(destinationPath))
            return response(false, requestId, null, { code: "lifedrive.file.already_exists", message_key: "error.file.already_exists", retryable: false, details: { path: destinationPath } })
        } catch (_) {}
        lapi.FilesMv(authSid, workPath(trashPath), workPath(destinationPath), false)
        const rootCid = lapi.FilesFlush(authSid, DRIVE_WORK_ROOT)
        const version = lapi.MFSetCid(authSid, driveMid, rootCid)
        lapi.FilesStat(authSid, committedUrl(driveMid, destinationPath))
        return response(true, requestId, { drive_mid: driveMid, version: version, original_path: originalPath, destination_path: destinationPath }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.trash.restore_failed", message_key: "error.trash.restore_failed", retryable: true })
    }
})(request, args)
