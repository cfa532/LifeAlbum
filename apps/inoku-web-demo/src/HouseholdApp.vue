<script setup lang="ts">
import { computed, onMounted, onUnmounted, nextTick, ref, watch } from "vue";
import QRCode from "qrcode";
import FilePagination from "./FilePagination.vue";
import { Camera, RefreshCw, ShieldCheck } from "lucide-vue-next";
import { defaultBrowserName } from "./browserName";
import { householdNonce, beginBrowserPairing, finishBrowserPairing, forgetHouseholdDevice, householdCall, householdFile, loadHousehold, HouseholdSessionEnded, type HouseholdBinding } from "./householdClient";

type FileRow = {path:string;display_name:string;kind:string;plaintext_size:number;original_path?:string;trash_path?:string};
type Device = {id:string;label:string;platform:string;state:string;last_seen:number;manage_devices:boolean};
type Pending = {request_id:string;label:string;verification_code:string};
const binding=ref<HouseholdBinding>();const label=ref(defaultBrowserName());const qrCanvas=ref<HTMLCanvasElement>();
const qrReady=ref(false);const pairingStatus=ref("");
const restoring=ref(true),restoreAvailable=ref(false);
let pairingGeneration=0,pollTimer:number|undefined;
const error=ref("");const busy=ref(false);const tab=ref("files");const files=ref<FileRow[]>([]);const trash=ref<FileRow[]>([]);
const devices=ref<Device[]>([]);const pending=ref<Pending[]>([]);const folder=ref("/");const newName=ref("");const selected=ref<FileRow>();
const rename=ref("");const devicesName=ref("");const targetDevice=ref<Device>();const name=ref("");const bio=ref("");const progress=ref("");
const listing=ref(false), filePage=ref(1), filePageSize=ref(50);
let listingGeneration=0;
const storageArea=computed<"files"|"backups">(()=>tab.value==="backups"||tab.value==="backup trash"?"backups":"files");
const children=computed(()=>files.value.filter(f=>f.path.slice(0,f.path.lastIndexOf("/"))===(folder.value==="/"?"":folder.value)));
const pageCount=computed(()=>Math.max(1,Math.ceil(children.value.length/filePageSize.value)));
const visiblePage=computed(()=>Math.min(filePage.value,pageCount.value));
const pageChildren=computed(()=>children.value.slice((visiblePage.value-1)*filePageSize.value,visiblePage.value*filePageSize.value));
watch([folder,filePageSize],()=>{filePage.value=1},{flush:"sync"});
watch(pageCount,count=>{filePage.value=Math.min(filePage.value,count)});
function clearSessionView(){listingGeneration++;listing.value=false;stopPairing();binding.value=undefined;files.value=[];trash.value=[];devices.value=[];pending.value=[];selected.value=undefined;targetDevice.value=undefined;folder.value="/";tab.value="files";name.value="";bio.value="";progress.value="";pairingStatus.value="";restoreAvailable.value=false}
async function act(fn:()=>Promise<void>){busy.value=true;error.value="";try{await fn()}catch(e){if(e instanceof HouseholdSessionEnded)clearSessionView();error.value=e instanceof Error?e.message:"Request failed"}finally{busy.value=false}}
async function refresh(){
  if(!binding.value)return;
  const path=folder.value,area=storageArea.value,generation=++listingGeneration;
  listing.value=true;
  try{
    const result=await householdCall<{objects:FileRow[];truncated?:boolean;storage_area?:string}>("drive_list",{path,recursive:"false",storage_area:area});
    if(generation!==listingGeneration||folder.value!==path||storageArea.value!==area)return;
    if(result.storage_area!==area)throw new Error("Update your node to use separate Files and backup storage.");
    files.value=result.objects.filter(file=>(file.path.slice(0,file.path.lastIndexOf("/"))||"/")===path);
    if(result.truncated)error.value="This folder listing is incomplete because the node’s listing limit was reached.";
  }finally{if(generation===listingGeneration)listing.value=false}
}
async function adopt(value:HouseholdBinding){binding.value=value;name.value=value.display_name;await refresh()}
function stopPairing(){pairingGeneration++;window.clearTimeout(pollTimer);qrReady.value=false}
async function pair(){
  if(busy.value)return;
  stopPairing();const generation=pairingGeneration;
  await act(async()=>{
    pairingStatus.value="Connecting to your node…";
    const request=await beginBrowserPairing(label.value);
    if(generation!==pairingGeneration)return;
    await nextTick();
    if(!qrCanvas.value)return;
    await QRCode.toCanvas(qrCanvas.value,request.payload,{width:300,margin:2});
    qrReady.value=true;pairingStatus.value="Scan this code in LifeDrive on your phone, then approve this browser.";
    const poll=async()=>{
      if(generation!==pairingGeneration)return;
      if(Date.now()/1000>=request.expires){stopPairing();pairingStatus.value="This code expired. Show a new code.";return}
      try {
        const result=await finishBrowserPairing();
        if(generation!==pairingGeneration)return;
        if(result.user_id){stopPairing();await adopt(result);return}
        pairingStatus.value="Waiting for approval on your phone…";
      }catch(e){if(generation!==pairingGeneration)return;pairingStatus.value=e instanceof Error?e.message:"The node did not respond. Retrying…"}
      pollTimer=window.setTimeout(poll,3000);
    };
    pollTimer=window.setTimeout(poll,3000);
  });
}
async function show(value:string){if(busy.value)return;listingGeneration++;folder.value="/";files.value=[];trash.value=[];selected.value=undefined;tab.value=value;await act(async()=>{
  if(value==="files"||value==="backups")await refresh();
  if(value==="trash"||value==="backup trash")trash.value=(await householdCall<{objects:FileRow[]}>("trash_list",{storage_area:storageArea.value})).objects;
  if(value==="devices"){const result=await householdCall<{devices:Device[];pending:Pending[]}>("devices.list");devices.value=result.devices;pending.value=result.pending}
  if(value==="profile"){const result=await householdCall<{profile:{display_name:string;bio:string}}>("profile_get");name.value=result.profile.display_name;bio.value=result.profile.bio}
})}
async function invite(op:string){await act(async()=>{const result=await householdCall(op);const url=URL.createObjectURL(new Blob([JSON.stringify(result,null,2)],{type:"application/json"}));const a=document.createElement("a");a.href=url;a.download="lifedrive-user.identity.json";a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)})}
async function approve(row:Pending){if(!confirm(`Does the new device show ${row.verification_code}?`))return;await act(async()=>{await householdCall("devices.approve",{request_id:row.request_id,verification_code:row.verification_code});pending.value=pending.value.filter(p=>p.request_id!==row.request_id);devices.value=(await householdCall<{devices:Device[]}>("devices.list")).devices})}
async function revoke(row:Device){if(!confirm(`Remove access for ${row.label}? Downloaded copies remain on that device.`))return;await act(async()=>{await householdCall("devices.revoke",{device_id:row.id});if(row.id===binding.value?.device_id){await forget();return};row.state="revoked"})}
async function forget(){await forgetHouseholdDevice();clearSessionView();error.value="";label.value=defaultBrowserName()}
async function restoreSession(){
  restoring.value=true;
  await act(async()=>{
    const stored=await loadHousehold();
    if(!stored){restoreAvailable.value=false;return}
    restoreAvailable.value=true;
    const current=await householdCall<HouseholdBinding>("identity.get");
    await adopt(current);restoreAvailable.value=false;
  });
  restoring.value=false;
}
async function openFolder(path:string){
  if(busy.value)return;
  await act(async()=>{folder.value=path;files.value=[];selected.value=undefined;await refresh()});
}
async function open(row:FileRow){if(row.kind==="folder"){await openFolder(row.path);return};await act(async()=>{const url=await householdFile(row.path,storageArea.value);const a=document.createElement("a");a.href=url;a.download=row.display_name;a.rel="noreferrer";a.click()})}
async function createFolder(){await act(async()=>{await householdCall("folder_create",{name:newName.value,parent_path:folder.value});newName.value="";await refresh()})}
async function upload(event:Event){const picked=Array.from((event.target as HTMLInputElement).files??[]);await act(async()=>{
  for(const file of picked){
    const begin=await householdCall<{upload_id:string;target_path:string;chunk_size:number}>("upload_begin",{name:file.name,parent_path:folder.value,size:String(file.size),upload_token:householdNonce()});
    try{for(let offset=0;offset<file.size;){const chunk=new Uint8Array(await file.slice(offset,offset+Math.min(begin.chunk_size,4*1024*1024)).arrayBuffer());const reply=await householdCall<{next_offset:number}>("upload_write",{upload_id:begin.upload_id,offset:String(offset)},chunk);if(reply.next_offset!==offset+chunk.length)throw new Error("Upload offset did not match");offset=reply.next_offset;progress.value=`${file.name} · ${Math.round(offset/Math.max(file.size,1)*100)}%`}
      await householdCall("upload_complete",{upload_id:begin.upload_id,size:String(file.size),mime_type:file.type||"application/octet-stream"});
    }catch(e){try{await householdCall("upload_abort",{upload_id:begin.upload_id})}catch{}throw e}
  }progress.value="";await refresh();
})}
async function move(){if(!selected.value)return;await act(async()=>{await householdCall("object_move",{source_path:selected.value!.path,destination_parent:folder.value,name:rename.value,storage_area:storageArea.value});selected.value=undefined;await refresh()})}
async function remove(row:FileRow){await act(async()=>{await householdCall("object_trash",{path:row.path,storage_area:storageArea.value});await refresh()})}
async function copyToFiles(row:FileRow){await act(async()=>{await householdCall("backup_copy_to_files",{source_path:row.path,destination_parent:"/",name:row.display_name});progress.value=`${row.display_name} copied to My files.`})}
async function restore(row:FileRow){await act(async()=>{await householdCall("trash_restore",{trash_path:row.trash_path??"",destination_parent:(row.original_path??row.path).slice(0,(row.original_path??row.path).lastIndexOf("/"))||"/",name:row.display_name,storage_area:storageArea.value});trash.value=trash.value.filter(f=>f!==row)})}
async function emptyTrash(){
  if(busy.value||!trash.value.length)return;
  const area=storageArea.value, snapshot=[...trash.value], title=area==="backups"?"Backup trash":"Files trash";
  if(!confirm(`Empty ${title}? Delete ${snapshot.length} items and everything inside their folders? You cannot restore them from Trash afterwards.`))return;
  await act(async()=>{
    let deleted=0;let lastFailure="";
    for(const row of snapshot){
      try{
        if(!row.trash_path)throw new Error("The item has no trash location. Refresh and try again.");
        await householdCall("object_purge",{trash_path:row.trash_path,storage_area:area});
        deleted++;trash.value=trash.value.filter(item=>item!==row);
      }catch(e){
        if(e instanceof HouseholdSessionEnded)throw e;
        lastFailure=e instanceof Error?e.message:"The node did not confirm deletion.";
      }
    }
    if(deleted!==snapshot.length)throw new Error(`Deleted ${deleted} of ${snapshot.length} items. The remaining items were not confirmed deleted. ${lastFailure}`);
  });
}
async function purge(row:FileRow){if(!confirm(`Permanently delete ${row.display_name}?`))return;await act(async()=>{await householdCall("object_purge",{trash_path:row.trash_path??"",storage_area:storageArea.value});trash.value=trash.value.filter(f=>f!==row)})}
onMounted(restoreSession);
onUnmounted(stopPairing);
</script>

<template>
  <main v-if="!binding" class="owner-auth-shell household-pairing-shell">
    <section class="owner-auth-card household-pairing-card" aria-labelledby="household-pairing-title">
      <div class="owner-auth-brand"><span class="brand-mark" aria-hidden="true"><span class="brand-seed"></span></span><strong>Inoku</strong></div>
      <div class="owner-auth-device">
        <span class="owner-auth-shield" aria-hidden="true"><ShieldCheck :size="29"/></span>
        <p class="eyebrow">YOUR LIFEDRIVE</p>
        <h1 id="household-pairing-title">{{restoring?'Opening your LifeDrive':restoreAvailable?'Reconnect to your drive':'Scan with your phone'}}</h1>
        <template v-if="restoring||restoreAvailable">
          <p>{{restoring?'Checking this browser’s saved pairing with your node…':'Your saved pairing is still here. Reconnect when your node is available.'}}</p>
          <p v-if="error" role="alert" class="owner-auth-error">{{error}}</p>
          <button class="primary-button owner-auth-submit" :disabled="busy" @click="restoreSession"><RefreshCw :size="17" :class="{'preview-spinner':busy}"/>{{busy?'Connecting…':'Try reconnecting'}}</button>
          <button v-if="!busy" class="owner-auth-secondary" @click="act(forget)">Pair this browser again</button>
        </template>
        <template v-else>
        <p>Open LifeDrive on your phone and scan this code. Approve this browser to open your drive; your phone’s identity stays on the phone.</p>
        <form @submit.prevent="pair">
          <label class="field-label">This browser’s name<input v-model="label" maxlength="80" autocomplete="off" required :disabled="busy||qrReady"/></label>
          <canvas v-show="qrReady" ref="qrCanvas" class="household-pairing-code" role="img" aria-label="Scan this pairing code with LifeDrive on your phone"></canvas>
          <p v-if="error" role="alert" class="owner-auth-error">{{error}}</p>
          <p v-else-if="pairingStatus" class="household-pairing-status" role="status"><RefreshCw v-if="busy" :size="15" class="preview-spinner"/>{{pairingStatus}}</p>
          <button class="primary-button owner-auth-submit" type="submit" :disabled="busy||!label.trim()"><RefreshCw v-if="busy" :size="17" class="preview-spinner"/><Camera v-else :size="17"/>{{busy?'Preparing code…':qrReady?'Show a new code':'Show the code'}}</button>
        </form>
        <p class="household-pairing-help">On your phone: <strong>Settings → My devices → Pair a browser</strong></p>
        </template>
        <small>This browser stays paired when you close or reopen it. Access expires after seven days without use. You can remove it from My devices on your phone at any time.</small>
      </div>
    </section>
  </main>
  <main v-else class="household-app">
    <header><a href="?household=1" class="brand">inoku <span>LifeDrive</span></a><span v-if="binding">{{binding.display_name}}’s drive</span></header>
    <p v-if="error" role="alert" class="notice">{{error}}</p>
    <div class="workspace">
      <nav aria-label="Drive navigation"><button v-for="item in ['files','backups','trash','backup trash','devices','profile']" :key="item" :aria-current="tab===item?'page':undefined" @click="show(item)">{{item==='devices'?'My devices':item}}</button></nav>
      <section v-if="tab==='files'||tab==='backups'">
        <div class="title-row"><h1>{{storageArea==='backups'?'Backups':'My files'}}</h1><label v-if="storageArea==='files'" class="file-button">Upload files<input type="file" multiple :disabled="busy" @change="upload"></label></div>
        <div class="actions"><button v-if="folder!=='/'" :disabled="busy" @click="openFolder(folder.slice(0,folder.lastIndexOf('/'))||'/')">← Up</button><span>{{folder}}</span><template v-if="storageArea==='files'"><input v-model="newName" placeholder="New folder name"><button :disabled="busy||!newName" @click="createFolder">Create folder</button></template></div>
        <p v-if="progress" role="status">{{progress}}</p><p v-if="listing" class="empty" role="status">Loading this folder…</p><p v-else-if="!children.length&&!error" class="empty">{{storageArea==='backups'?'No backups here yet. Enable Photos or iOS Files in the phone’s Auto sync settings.':'Your space is ready. Add a file or create a folder.'}}</p>
        <FilePagination v-if="children.length>25" :page="visiblePage" :page-size="filePageSize" :total="children.length" @page="filePage=$event" @page-size="filePageSize=$event"/>
        <ul class="rows"><li v-for="file in pageChildren" :key="file.path"><button class="file-name" :disabled="busy" @click="open(file)">{{file.kind==='folder'?'▣':'▤'}} {{file.display_name}}</button><span>{{file.kind==='folder'?'Folder':new Intl.NumberFormat().format(file.plaintext_size)+' bytes'}}</span><button v-if="storageArea==='files'" :disabled="busy" @click="selected=file;rename=file.display_name">Rename</button><button v-else :disabled="busy" @click="copyToFiles(file)">Copy to My files</button><button :disabled="busy" @click="remove(file)">Trash</button></li></ul>
        <form v-if="selected" @submit.prevent="move"><label>Rename {{selected.display_name}}<input v-model="rename"></label><button :disabled="busy">Save</button><button type="button" @click="selected=undefined">Cancel</button></form>
      </section>
      <section v-if="tab==='trash'||tab==='backup trash'"><div class="title-row"><h1>{{storageArea==='backups'?'Backup trash':'Files trash'}}</h1><button :disabled="busy||!trash.length" @click="emptyTrash">{{busy?'Working…':'Empty Trash'}}</button></div><p v-if="!trash.length" class="empty">Nothing in Trash.</p><ul class="rows"><li v-for="file in trash" :key="file.trash_path"><span>{{file.display_name}}</span><button :disabled="busy" @click="restore(file)">Restore</button><button :disabled="busy" @click="purge(file)">Delete permanently</button></li></ul></section>
      <section v-if="tab==='devices'">
        <div class="title-row"><h1>My devices</h1><button :disabled="busy||!binding.manage_devices" @click="invite('devices.invite')">Add device</button></div>
        <p>Each device has its own identity. Removing one leaves your other devices connected.</p>
        <div v-for="request in pending" :key="request.request_id" class="approval"><strong>{{request.label}} · {{request.verification_code}}</strong><button @click="approve(request)">Approve matching device</button></div>
        <ul class="rows"><li v-for="device in devices" :key="device.id"><span><strong>{{device.label}}</strong><small>{{device.platform}} · {{device.state}}{{device.id===binding.device_id?' · This device':''}}<br>{{device.last_seen?'Last active '+new Date(device.last_seen*1000).toLocaleString():'Not used yet'}}</small></span><template v-if="device.state==='active'&&binding.manage_devices"><button @click="targetDevice=device;devicesName=device.label">Rename</button><button @click="revoke(device)">Remove access</button></template></li></ul>
        <form v-if="targetDevice" @submit.prevent="act(async()=>{await householdCall('devices.rename',{device_id:targetDevice!.id,label:devicesName});targetDevice!.label=devicesName;targetDevice=undefined})"><label>Device name<input v-model="devicesName"></label><button :disabled="busy">Save name</button></form>
        <button v-if="binding.administrator&&binding.manage_devices" @click="invite('household.invite')">Invite another user</button>
        <p v-if="!binding.manage_devices" class="muted">An existing device manager can promote this browser to manage devices.</p>
        <button class="secondary" @click="forget">Forget this browser’s local identity</button>
      </section>
      <section v-if="tab==='profile'"><h1>Your profile</h1><form @submit.prevent="act(async()=>{await householdCall('profile_set',{display_name:name,bio});binding!.display_name=name})"><label>Display name<input v-model="name" maxlength="80"></label><label>About<textarea v-model="bio" maxlength="500"></textarea></label><button :disabled="busy">Save profile</button></form></section>
    </div>
  </main>
</template>

<style scoped>
.household-pairing-shell{padding:22px 20px;min-height:100svh}
.household-pairing-card{padding:38px;border-radius:28px}
.household-pairing-code{display:block;width:300px;max-width:100%;height:auto;margin:24px auto 0;border-radius:14px;background:#fff;box-shadow:0 1px 3px rgba(20,44,28,.16)}
.household-pairing-status{display:flex;align-items:center;gap:8px;margin:16px 0 0;color:var(--muted);font-size:13px;line-height:1.5}
.household-pairing-status svg{flex-shrink:0}
.owner-auth-device > .household-pairing-help{margin:0 0 16px;color:#4e6d57;font-size:13px;text-align:center}
.household-pairing-card .owner-auth-error{overflow-wrap:anywhere}
@media(max-width:380px){.household-pairing-shell{padding:16px}.household-pairing-card{padding:28px 24px;border-radius:22px}}
.household-app{max-width:1160px;margin:auto;padding:32px;color:#283c34;font:16px/1.6 system-ui;background:#f5f3ed;min-height:100vh}.household-app header,.title-row,.actions{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap}.brand{font-size:30px;font-weight:750;color:inherit;text-decoration:none}.brand span{font-size:14px;font-weight:500;margin-left:12px}.household-app h1{font-size:32px;line-height:1.2;margin-bottom:24px}.household-app label{display:block;margin:16px 0}.household-app input,.household-app textarea{display:block;width:100%;box-sizing:border-box;border:1px solid #cbd1c6;border-radius:9px;background:#fffdf8;padding:11px;font:inherit}.household-app button,.file-button{cursor:pointer;border:1px solid #bbc9b9;border-radius:9px;background:#e2eadc;color:#283c34;padding:9px 15px;font:inherit}.household-app button:disabled{opacity:.5;cursor:wait}.household-app button:focus-visible,.household-app input:focus-visible,.household-app textarea:focus-visible{outline:3px solid #7f9e6f;outline-offset:2px}.file-button input{display:none}.notice{padding:16px;background:#fbe8dc;border-radius:12px}.muted,.empty{color:#637065}.approval{background:#eaf0e4;padding:20px;margin:18px 0;border-radius:12px;display:flex;flex-wrap:wrap;align-items:center;gap:20px}.approval strong{font-family:monospace;font-size:24px}.workspace{display:grid;grid-template-columns:170px 1fr;gap:36px;margin-top:48px}.workspace nav{display:flex;flex-direction:column;gap:8px}.workspace nav button{text-align:left;text-transform:capitalize;background:transparent;border-color:transparent}.workspace nav button[aria-current]{background:#e2eadc}.rows{list-style:none;padding:0}.rows li{display:flex;align-items:center;gap:16px;border-bottom:1px solid #dcdfd3;padding:16px 0}.rows li>:first-child{flex:1}.rows small{display:block;color:#637065}.file-name{text-align:left;background:transparent!important;border:none!important}.empty{padding:48px 0}.secondary{display:block;margin-top:32px}.household-app form{max-width:500px}@media(max-width:700px){.household-app{padding:20px}.workspace{grid-template-columns:1fr;gap:16px}.workspace nav{flex-direction:row;flex-wrap:wrap}.rows li{flex-wrap:wrap}.rows li>:first-child{flex-basis:100%}}
</style>
