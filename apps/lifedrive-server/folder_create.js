((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const DRIVE_ID = "lifeDrive"

    function mimeiUrl(mid, version, path) { return "mm://" + mid + ":" + version + (path.charAt(0) === "/" ? path : "/" + path) }
    function requestIdOf(value) { return value && typeof value.request_id === "string" ? value.request_id : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000) }
    function response(success, requestId, data, error) { const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }; if (success) result.data = data; else result.error = error; return result }
    function cleanName(value) {
        if (typeof value !== "string") return ""
        const name = value.trim().slice(0, 255)
        return !name || name === "." || name === ".." || name === ".lifedrive-trash" || name.indexOf("/") >= 0 || name.indexOf("\\") >= 0 || name.indexOf("\0") >= 0 ? "" : name
    }
    function normalizeDirectory(value) {
        if (value === undefined || value === null || value === "" || value === "root") return "/"
        if (typeof value !== "string" || value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0) throw new Error("invalid path")
        const parts = value.split("/").filter(Boolean)
        if (parts[0] === ".lifedrive-trash" || parts.some(part => part === "." || part === "..")) throw new Error("invalid path")
        return "/" + parts.join("/")
    }
    function joinPath(parent, name) { return (parent === "/" ? "" : parent) + "/" + name }
    function ensureDirectory(authSid, driveMid, path) {
        const parts = path.split("/").filter(Boolean)
        let current = ""
        for (let index = 0; index < parts.length; index += 1) {
            current += "/" + parts[index]
            const target = mimeiUrl(driveMid, "cur", current)
            try { lapi.FilesMkdir(authSid, target, true) }
            catch (error) {
                try { lapi.FilesStat(authSid, target) }
                catch (_) { throw error }
            }
        }
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const name = cleanName(safeRequest.name)
    let authSid = "", driveMid = ""
    if (!name) return response(false, requestId, null, { code: "lifedrive.request.invalid_folder", message_key: "error.request.invalid_folder", retryable: false })

    try {
        const parent = normalizeDirectory(safeRequest.parent_path)
        const path = joinPath(parent, name)
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "folder", resource_id: DRIVE_ID, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        const opened = lapi.RunMApp("drive_open", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!opened || opened.success !== true || !opened.data) return opened

        driveMid = opened.data.drive_mid
        authSid = lapi.BELoginAsAuthor()
        ensureDirectory(authSid, driveMid, path)
        const version = lapi.MMBackup(authSid, driveMid, "")
        const now = new Date().toISOString()
        return response(true, requestId, { drive_mid: driveMid, version: version, object: { object_id: path, path: path, kind: "folder", display_name: name, parent_id: parent === "/" ? "root" : parent, parent_path: parent === "/" ? "root" : parent, media_type: "inode/directory", plaintext_size: 0, created_at: now, modified_at: now } }, null)
    } catch (error) {
        if (authSid && driveMid) { try { lapi.MMRestore(authSid, driveMid, "last") } catch (_) {} }
        return response(false, requestId, null, { code: "lifedrive.folder.create_failed", message_key: "error.folder.create_failed", retryable: true })
    }
})(request, args)
