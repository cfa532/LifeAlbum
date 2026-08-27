((request, args) => {
    "use strict"

    const API_VERSION = "v1"
    const USERNAME_APP_ID = ""
    const USERNAME_EXT = "inoku.username/v1"
    const USERNAME_DATA_KEY = "inoku.username"
    const USERNAME_TYPE = 2
    const USERNAME_RIGHT = 0x07276704

    function requestIdOf(value) {
        return value && typeof value.request_id === "string" && value.request_id.length > 0 && value.request_id.length <= 128
            ? value.request_id
            : "req_" + Date.now() + "_" + Math.floor(Math.random() * 1000000)
    }

    function response(success, requestId, data, error) {
        const result = { success: success, api_version: API_VERSION, request_id: requestId, server_time: new Date().toISOString() }
        if (success) result.data = data
        else result.error = error
        return result
    }

    function containsProvider(value) {
        if (value === null || value === undefined || value === "") return false
        let current = value
        for (let index = 0; index < 2 && typeof current === "string"; index += 1) {
            const trimmed = current.trim()
            if (!trimmed || trimmed === "null" || trimmed === "[]" || trimmed === "{}") return false
            try { current = JSON.parse(trimmed) }
            catch (_) { return true }
        }
        if (Array.isArray(current)) return current.some(containsProvider)
        if (current && typeof current === "object") return Object.keys(current).some(key => containsProvider(current[key]))
        return Boolean(current)
    }

    const safeRequest = request && typeof request === "object" ? request : {}
    const requestId = requestIdOf(safeRequest)
    const username = typeof safeRequest.username === "string" ? safeRequest.username.trim().toLowerCase() : ""
    const appMid = typeof safeRequest.app_mid === "string" && /^[A-Za-z0-9_-]{8,256}$/.test(safeRequest.app_mid) ? safeRequest.app_mid : ""
    const operation = safeRequest.operation === "reserve" ? "reserve" : "check"

    if ((safeRequest.api_version || API_VERSION) !== API_VERSION) {
        return response(false, requestId, null, { code: "inoku.registry.unsupported_version", retryable: false })
    }
    if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(username)) {
        return response(false, requestId, null, { code: "inoku.registry.invalid_username", retryable: false })
    }
    if (operation === "reserve" && !appMid) {
        return response(false, requestId, null, { code: "inoku.registry.invalid_app_mid", retryable: false })
    }

    try {
        const callerSid = typeof safeRequest.sid === "string" ? safeRequest.sid : ""
        const authorSid = lapi.BELoginAsAuthor()
        const callerUid = callerSid ? lapi.GetVar(callerSid, "userid") : ""
        const authorUid = lapi.GetVar(authorSid, "userid")
        if (!callerUid || callerUid !== authorUid) {
            return response(false, requestId, null, { code: "inoku.registry.node_authorization_required", retryable: false })
        }

        // The empty application ID, fixed extension/type/right, normalized
        // username mark, and the single AV1 program identity form one global
        // deterministic namespace. Household app IDs never enter this derivation.
        const usernameMid = lapi.MMCreate(authorSid, USERNAME_APP_ID, USERNAME_EXT, username, USERNAME_TYPE, USERNAME_RIGHT)
        // TweetBackendApp treats a provider for the deterministic username MID
        // as proof that the name is already registered. Inspect the raw provider
        // structure here so private-LAN providers count too. A lookup failure is
        // allowed to reach the outer catch and fails registration closed.
        const providerExists = containsProvider(lapi.GetVar("", "mmprovsips", usernameMid))

        if (providerExists && operation === "reserve" && appMid) {
            try {
                const existingSid = lapi.MMOpen(authorSid, usernameMid, "last")
                let existing = lapi.Get(existingSid, USERNAME_DATA_KEY)
                if (typeof existing === "string") {
                    try { existing = JSON.parse(existing) }
                    catch (_) { existing = null }
                }
                if (existing && existing.username === username && existing.app_mid === appMid) {
                    return response(true, requestId, {
                        username: username,
                        username_mid: usernameMid,
                        app_mid: appMid,
                        domain: username + ".inoku.uk",
                        reserved: true,
                        already_reserved: true
                    }, null)
                }
            } catch (_) {}
        }
        if (providerExists) {
            return response(false, requestId, null, {
                code: "inoku.registry.username_taken",
                retryable: false,
                details: { username: username, username_mid: usernameMid }
            })
        }
        if (operation === "check") {
            return response(true, requestId, { username: username, username_mid: usernameMid, available: true }, null)
        }

        const usernameSid = lapi.MMOpen(authorSid, usernameMid, "cur")
        lapi.Set(usernameSid, USERNAME_DATA_KEY, {
            username: username,
            app_mid: appMid,
            domain: username + ".inoku.uk",
            created_at: new Date().toISOString()
        })
        lapi.MMBackup(authorSid, usernameMid, "Inoku username reservation")
        lapi.MiMeiPublish(authorSid, "", usernameMid)

        return response(true, requestId, {
            username: username,
            username_mid: usernameMid,
            app_mid: appMid,
            domain: username + ".inoku.uk",
            reserved: true
        }, null)
    } catch (error) {
        if (typeof lapi !== "undefined" && lapi && typeof lapi.Error === "function") {
            lapi.Error("Inoku username registration failed: request_id=%s username=%s operation=%s", requestId, username, operation)
        }
        return response(false, requestId, null, { code: "inoku.registry.registration_failed", retryable: true })
    }
})(request, args)
