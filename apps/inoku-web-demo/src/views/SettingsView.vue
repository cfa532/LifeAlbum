<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { inject } from "vue";
import { RefreshCw, Info, Check, ChevronRight, ShieldCheck, Wifi } from "lucide-vue-next";
export default {
  components: { RefreshCw, Info, Check, ChevronRight, ShieldCheck, Wifi },
  setup: () => inject<Record<string, unknown>>("lifedrive-app")!,
};
</script>

<template>
<section class="page inner-page settings-page">
          <div class="page-title-row"><div><p class="eyebrow">{{ t("YOUR LIFEDRIVE") }}</p><h1>{{ t("Settings") }}</h1></div></div>
          <section class="panel storage-settings-panel">
            <div class="storage-overview">
              <div class="storage-overview-copy">
                <p class="eyebrow">{{ t("STORAGE") }}</p>
                <h2>{{storageSettings?`${formatSize(serverUsedBytes)} used`:t("{0} in files", formatSize(usedBytes))}}</h2>
                <p>
                  <template v-if="storageSettings">{{ t("{0} total ·", storageSettings.storage_max) }} </template>{{ t("{0} in LifeDrive files · {1} item{2}", formatSize(usedBytes), items.filter(i=>!i.trashedAt).length, items.filter(i=>!i.trashedAt).length===1?'':'s') }}
                </p>
              </div>
              <div class="storage-usage-ring" :style="{background:`conic-gradient(var(--terracotta) 0 ${Math.max(storageUsagePercent,1)}%, #e8e5dd ${Math.max(storageUsagePercent,1)}% 100%)`}">
                <div><strong>{{storageSettings?`${Math.round(storageUsagePercent)}%`:items.filter(i=>!i.trashedAt).length}}</strong><small>{{storageSettings?t("used"):t("items")}}</small></div>
              </div>
            </div>
            <div v-if="storageSettings" class="capacity-summary">
              <div><strong>{{ t("{0} used", formatSize(serverUsedBytes)) }}</strong><span>{{ t("{0} limit", storageSettings.storage_max) }}</span></div>
              <div class="capacity-track"><span :style="{width:`${storageUsagePercent}%`}"></span></div>
            </div>
            <div v-if="pairedBinding?.administrator||demoMode" class="storage-limit-section">
              <div class="storage-limit-heading"><div><p class="eyebrow">{{ t("STORAGE LIMIT") }}</p><h3>{{ t("Maximum storage") }}</h3></div><span v-if="storageSettings">{{storageSettings.storage_max}}</span></div>
              <div class="capacity-form">
                <label><span>{{ t("Limit") }}</span><div><input v-model="storageLimitGb" inputmode="numeric" pattern="[0-9]*" :aria-label="t(&quot;Maximum storage in gigabytes&quot;)"/><strong>{{ t("GB") }}</strong></div></label>
                <button class="primary-button" :disabled="storageBusy||!storageLimitGb" @click="saveStorageLimit"><RefreshCw v-if="storageBusy" class="preview-spinner" :size="16"/>{{storageSaving?t("Saving…"):storageBusy?t("Loading…"):t("Save limit")}}</button>
              </div>
              <p class="capacity-note"><Info :size="17"/><span>{{ t("This limit includes LifeDrive and any other data saved on this server.") }}</span></p>
              <p v-if="storageRestartRequired" class="capacity-restart"><Check :size="17"/>{{ t("Saved. Restart the server to use the new limit.") }}</p>
              <p v-if="storageError" class="capacity-error">{{storageError}}</p>
            </div>
            <div v-if="storageSettings?.leither_root||storageSettings?.leither_port" class="storage-limit-section leither-location">
              <dl>
                <div v-if="storageSettings.leither_root"><dt>{{ t("Leither folder") }}</dt><dd><code>{{storageSettings.leither_root}}</code></dd></div>
                <div v-if="storageSettings.leither_port"><dt>{{ t("Leither port") }}</dt><dd>{{storageSettings.leither_port}}</dd></div>
              </dl>
              <p v-if="storageSettings.leither_port" class="capacity-note"><Wifi :size="17"/><span>{{ t("Without port forwarding, LePan works only on your local network. That is fine, and it keeps your data safer. To reach LePan from outside your home, open TCP port {0} on your router and forward it to the LePan server.", storageSettings.leither_port) }}</span></p>
            </div>
            <div class="settings-technical-link"><button class="text-button" @click="modal='info'"><Info :size="16"/>{{ t("View technical details") }}<ChevronRight :size="15"/></button></div>
          </section>
          <section v-if="members.length" class="panel transfer-panel">
            <div class="panel-heading"><h2>{{ t("People on this node") }}</h2></div><article v-for="member in members" :key="member.user_id" class="member-row"><div class="transfer-main"><strong>{{member.display_name||t("Member")}}</strong><span>{{t(member.state)}}{{member.administrator?t(" · administrator"):""}}</span></div></article>
          </section>
          <section class="panel transfer-panel">
            <div class="panel-heading"><h2>{{ t("My devices") }}</h2><span>{{devicesLoading?t("Loading…"):`${devices.filter(row=>row.state==='active').length} active`}}</span></div>
            <p v-if="devicesError" class="capacity-error" role="alert">{{devicesError}}</p>
            <article v-for="row in pendingDevices" :key="row.request_id" class="transfer-row compact"><span class="transfer-type"><ShieldCheck :size="22"/></span><div class="transfer-main"><strong>{{ t("{0} is waiting for approval", row.label||t("New device")) }}</strong><span>{{ t("Match code:") }}<code>{{row.verification_code}}</code></span></div><button class="text-button" :disabled="deviceBusy" @click="approveDevice(row)">{{ t("Approve this device") }}</button></article>
            <article v-for="row in currentDevices" :key="row.id" class="transfer-row compact"><span class="transfer-type"><Wifi :size="22"/></span><div class="transfer-main"><strong>{{row.label||t("Device")}}<template v-if="row.id===pairedBinding?.device_id">{{ t("· This device") }}</template></strong><span>{{row.platform}} · {{t(row.state)}}<template v-if="row.last_seen">{{ t("· last active {0}", new Date(row.last_seen*1000).toLocaleString(language)) }}</template></span></div><template v-if="row.state==='active'"><button v-if="pairedBinding?.manage_devices||row.id===pairedBinding?.device_id" class="text-button" :disabled="deviceBusy" @click="renameDevice(row)">{{ t("Rename") }}</button><button v-if="pairedBinding?.manage_devices&&!row.manage_devices" class="text-button" :disabled="deviceBusy" @click="manageDevice('devices.promote',{device_id:row.id})">{{ t("Allow device management") }}</button><button v-if="pairedBinding?.manage_devices" class="danger-text-button" :disabled="deviceBusy" @click="removeDevice(row)">{{ t("Remove access") }}</button></template><button v-else-if="pairedBinding?.manage_devices" class="text-button" :disabled="deviceBusy" @click="forgetDevice(row)">{{ t("Forget") }}</button></article>
          </section>
        </section>
</template>
