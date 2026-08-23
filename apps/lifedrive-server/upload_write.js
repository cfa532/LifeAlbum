((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const MAX_CHUNK = 524288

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

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const uploadId = typeof safeRequest.upload_id === "string" ? safeRequest.upload_id : ""
    const offset = Number(safeRequest.offset)
    let chunk = null
    try {
        if (args && args.length) chunk = new Uint8Array(args[0])
    } catch (_) {}

    if (!uploadId || !Number.isInteger(offset) || offset < 0 || !chunk || chunk.length === 0 || chunk.length > MAX_CHUNK) {
        return response(false, requestId, null, { code: "lifedrive.request.invalid_chunk", message_key: "error.request.invalid_chunk", retryable: false })
    }

    try {
        const access = lapi.RunMApp("access_check", { aid: safeRequest.aid, ver: "last", api_version: API_VERSION, request_id: requestId, action: "modify", resource_kind: "file", resource_id: "lifeDrive", compatibility_grant: safeRequest.compatibility_grant }, [])
        if (!access || access.success !== true || !access.data || access.data.allowed !== true) {
            return response(false, requestId, null, { code: "lifedrive.security.permission_denied", message_key: "error.security.permission_denied", retryable: false })
        }
        const count = lapi.MFSetData(uploadId, chunk, offset)
        return response(true, requestId, { upload_id: uploadId, offset: offset, received: count, next_offset: offset + Number(count) }, null)
    } catch (error) {
        return response(false, requestId, null, { code: "lifedrive.upload.write_failed", message_key: "error.upload.write_failed", retryable: true })
    }
})(request, args)
