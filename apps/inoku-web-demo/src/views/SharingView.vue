<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { inject } from "vue";
import { RefreshCw, Upload, Check, Trash2, Copy, X, Link2, Inbox, ArrowDownToLine } from "lucide-vue-next";
export default {
  components: { RefreshCw, Upload, Check, Trash2, Copy, X, Link2, Inbox, ArrowDownToLine },
  setup: () => inject<Record<string, unknown>>("lifedrive-app")!,
};
</script>

<template>
<section class="page inner-page sharing-page">
          <div class="page-title-row"><div><p class="eyebrow">{{ t("OUTSIDE YOUR DRIVE") }}</p><h1>{{ t("Sharing") }}</h1></div><div class="sharing-actions"><button class="icon-button" :disabled="sharesLoading" :aria-label="t(&quot;Refresh&quot;)" :title="t(&quot;Refresh&quot;)" @click="loadShares();loadPendingDeliveries()"><RefreshCw :size="17" :class="{'preview-spinner':sharesLoading}"/></button><button class="primary-button" @click="openRequestFiles(null)"><Upload :size="16"/>{{ t("Request files") }}</button></div></div>
          <div class="sharing-layout">
            <div class="sharing-main">
              <!-- What other people sent over your request links, before it reaches your drive. -->
              <section class="panel sharing-panel sharing-approvals">
                <header class="sharing-panel-head"><span class="sharing-section-icon"><Inbox :size="19"/></span><h2>{{ t("Needs your approval") }}</h2><span v-if="pendingDeliveries.length" class="count-pill">{{pendingDeliveries.length}}</span><button v-if="pendingDeliveries.length>1" class="secondary-button compact-button sharing-approve-all" :disabled="!!pendingBusy" @click="approveAllDeliveries"><Check :size="15"/>{{ t("Approve all") }}</button></header>
                <p v-if="!pendingDeliveries.length" class="sharing-empty">{{ t("Nothing to approve. Files sent over your request links wait here until you keep or discard them.") }}</p>
                <article v-for="delivery in pendingDeliveries" :key="delivery.pending_path" class="sharing-row sharing-row-delivery"><span class="row-icon" :class="[accent(delivery.kind as Kind),fileVisualClass(delivery.display_name,delivery.kind as Kind)]" :data-file-badge="fileBadge(delivery.display_name,delivery.kind as Kind)"><component :is="fileIcon(delivery.display_name,delivery.kind as Kind)" :size="22"/></span><div class="sharing-row-main"><strong :title="delivery.display_name">{{delivery.display_name}}</strong><span>{{ t("{0} · to {1}", formatSize(delivery.plaintext_size), delivery.destination==='/'?t("Files"):delivery.destination||t("a removed link")) }}<template v-if="delivery.discard_at">{{ t("· discarded {0} unless kept", shortDate(delivery.discard_at*1000)) }}</template></span></div><div class="sharing-row-actions"><button class="secondary-button compact-button" :disabled="!!pendingBusy" @click="acceptDelivery(delivery)"><Check :size="15"/>{{ t("Keep") }}</button><button class="icon-button danger-icon" :aria-label="t(&quot;Discard this file&quot;)" :title="t(&quot;Discard&quot;)" :disabled="!!pendingBusy" @click="rejectDelivery(delivery)"><Trash2 :size="16"/></button></div></article>
              </section>
            <aside class="panel sharing-panel sharing-receive">
              <header class="sharing-panel-head"><span class="sharing-section-icon"><ArrowDownToLine :size="19"/></span><h2>{{ t("Open a shared link") }}</h2></header>
              <p class="sharing-hint">{{ t("Save a file someone shared with you to your node.") }}</p>
              <form class="sharing-receive-form" @submit.prevent="openReceivedLink">
                <input v-model="receivedLinkText" spellcheck="false" autocomplete="off" :aria-label="t(&quot;Shared link&quot;)" :placeholder="t(&quot;Shared link&quot;)"/>
                <input v-if="receiveNeedsPassword" v-model="receivePassword" type="password" autocomplete="off" :aria-label="t(&quot;Share password&quot;)" :placeholder="t(&quot;Share password&quot;)"/>
                <button class="secondary-button" type="submit" :disabled="receiveBusy||!receivedLinkText.trim()">{{receiveBusy&&!receivedFile?t("Opening…"):t("Open link")}}</button>
              </form>
              <div v-if="receiveLiveUrl" class="notice-card"><p>{{t("This is a live network link. Open it to browse or download the shared files.")}}</p><a class="secondary-button" :href="receiveLiveUrl" target="_blank" rel="noopener noreferrer">{{t("Open link")}}</a></div>
              <template v-if="receivedFile">
                <label class="field-label sharing-save-name">{{ t("Save as") }}<input v-model="receiveSaveName" :disabled="receiveBusy||receivePinned"/></label>
                <button class="primary-button sharing-save" :disabled="receiveBusy||receivePinned||!receiveSaveName.trim()" @click="saveReceivedFile">{{receivePinned?t("Saved on your node"):receiveBusy?t("Saving…"):t("Save on my node")}}</button>
                <p class="sharing-hint">{{ t("Pins the file on your node and adds it to Files.") }}</p>
              </template>
              <p v-if="receiveError" class="capacity-error" role="alert">{{receiveError}}</p>
            </aside>
              <!-- Request links: ways for others to send files in, not links to your files. -->
              <section class="panel sharing-panel">
                <header class="sharing-panel-head"><span class="sharing-section-icon"><Upload :size="19"/></span><h2>{{ t("Request links") }}</h2><span v-if="requestLinks.length" class="count-pill">{{requestLinks.length}}</span></header>
                <p class="sharing-hint">{{ t("Someone without LifeDrive can send files into one folder. Always password protected.") }}</p>
                <p v-if="!requestLinks.length&&!sharesLoading" class="sharing-empty">{{ t("No request links. Use Request files to make one.") }}</p>
                <article v-for="share in requestLinks" :key="share.token" class="sharing-row"><span class="sharing-link-icon"><Upload :size="18"/></span><div class="sharing-row-main"><strong :title="shareTitle(share)">{{shareTitle(share)}}</strong><span>{{ t("{0} of {1} files · expires {2}", share.viewers_used, share.max_viewers, shortDate(share.expires_at)) }}<template v-if="share.exhausted">{{ t("· used up") }}</template><template v-if="share.auto_approve">{{ t("· approves automatically") }}</template></span></div><button class="sharing-url" :title="t(&quot;Copy {0}&quot;, shareLinkFor(share.token))" @click="copyShareLink(share)"><code>{{shareLinkFor(share.token)}}</code><Copy :size="14"/><span class="sharing-copy-label">{{ t("Copy") }}</span></button><div class="sharing-row-actions"><button class="icon-button danger-icon" :aria-label="t(&quot;Revoke this link&quot;)" :title="t(&quot;Revoke&quot;)" @click="revokeShare(share)"><X :size="17"/></button></div></article>
              </section>
              <section class="panel sharing-panel">
                <header class="sharing-panel-head"><span class="sharing-section-icon"><Link2 :size="19"/></span><h2>{{ t("Links you shared") }}</h2><span v-if="fileLinks.length" class="count-pill">{{fileLinks.length}}</span></header>
                <p v-if="!fileLinks.length&&!sharesLoading" class="sharing-empty">{{ t("No links yet. Open a file’s menu and choose Share.") }}</p>
                <article v-for="share in fileLinks" :key="share.token" class="sharing-row"><span class="sharing-link-icon"><Link2 :size="18"/></span><div class="sharing-row-main"><strong :title="share.path">{{shareTitle(share)}}</strong><span v-if="share.source==='network'" class="sharing-source">{{ t("Live network drive") }} · {{share.network_name}}</span><span>{{ share.max_viewers&&share.expires_at?t("{0} of {1} opens · expires {2}", share.viewers_used, share.max_viewers, shortDate(share.expires_at)):[share.max_viewers?t("{0} of {1} opens", share.viewers_used, share.max_viewers):t("Unlimited opens"), share.expires_at?t("Expires {0}", shortDate(share.expires_at)):t("Never expires")].join(" · ") }}<template v-if="share.password_protected">{{ t("· password") }}</template><template v-if="share.exhausted">{{ t("· used up") }}</template></span></div><button class="sharing-url" :title="t(&quot;Copy {0}&quot;, shareLinkFor(share.token))" @click="copyShareLink(share)"><code>{{shareLinkFor(share.token)}}</code><Copy :size="14"/><span class="sharing-copy-label">{{ t("Copy") }}</span></button><div class="sharing-row-actions"><button class="icon-button danger-icon" :aria-label="t(&quot;Revoke this link&quot;)" :title="t(&quot;Revoke&quot;)" @click="revokeShare(share)"><X :size="17"/></button></div></article>
              </section>
            </div>

          </div>
        </section>
</template>
