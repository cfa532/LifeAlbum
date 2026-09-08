<script setup lang="ts">
import { computed, onMounted, onUnmounted, nextTick, ref } from "vue";
import QRCode from "qrcode";
import { householdNonce, beginBrowserPairing, finishBrowserPairing, forgetHouseholdDevice, householdCall, householdFile, loadHousehold, type HouseholdBinding } from "./householdClient";

type FileRow = {path:string;display_name:string;kind:string;plaintext_size:number;trash_path?:string};
type Device = {id:string;label:string;platform:string;state:string;last_seen:number;manage_devices:boolean};
type Pending = {request_id:string;label:string;verification_code:string};
const binding=ref<HouseholdBinding>();const label=ref("My browser");const qrCanvas=ref<HTMLCanvasElement>();
const qrReady=ref(false);const pairingStatus=ref("");
let pairingGeneration=0,pollTimer:number|undefined;
const error=ref("");const busy=ref(false);const tab=ref("files");const files=ref<FileRow[]>([]);const trash=ref<FileRow[]>([]);
const devices=ref<Device[]>([]);const pending=ref<Pending[]>([]);const folder=ref("/");const newName=ref("");const selected=ref<FileRow>();
const rename=ref("");const devicesName=ref("");const targetDevice=ref<Device>();const name=ref("");const bio=ref("");const progress=ref("");
const children=computed(()=>files.value.filter(f=>f.path.slice(0,f.path.lastIndexOf("/"))===(folder.value==="/"?"":folder.value)));
async function act(fn:()=>Promise<void>){busy.value=true;error.value="";try{await fn()}catch(e){error.value=e instanceof Error?e.message:"Request failed"}finally{busy.value=false}}
async function refresh(){
  if(!binding.value)return;
  files.value=(await householdCall<{objects:FileRow[]}>("drive_list")).objects;
}
async function adopt(value:HouseholdBinding){binding.value=value;name.value=value.display_name;await refresh()}
function stopPairing(){pairingGeneration++;window.clearTimeout(pollTimer);qrReady.value=false}
async function pair(){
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
async function show(value:string){tab.value=value;await act(async()=>{
  if(value==="files")await refresh();
  if(value==="trash")trash.value=(await householdCall<{objects:FileRow[]}>("trash_list")).objects;
  if(value==="devices"){const result=await householdCall<{devices:Device[];pending:Pending[]}>("devices.list");devices.value=result.devices;pending.value=result.pending}
  if(value==="profile"){const result=await householdCall<{profile:{display_name:string;bio:string}}>("profile_get");name.value=result.profile.display_name;bio.value=result.profile.bio}
})}
async function invite(op:string){await act(async()=>{const result=await householdCall(op);const url=URL.createObjectURL(new Blob([JSON.stringify(result,null,2)],{type:"application/json"}));const a=document.createElement("a");a.href=url;a.download="lifedrive-user.identity.json";a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)})}
async function approve(row:Pending){if(!confirm(`Does the new device show ${row.verification_code}?`))return;await act(async()=>{await householdCall("devices.approve",{request_id:row.request_id,verification_code:row.verification_code});pending.value=pending.value.filter(p=>p.request_id!==row.request_id);devices.value=(await householdCall<{devices:Device[]}>("devices.list")).devices})}
async function revoke(row:Device){if(!confirm(`Remove access for ${row.label}? Downloaded copies remain on that device.`))return;await act(async()=>{await householdCall("devices.revoke",{device_id:row.id});if(row.id===binding.value?.device_id){await forget();return};row.state="revoked"})}
async function forget(){stopPairing();await forgetHouseholdDevice();binding.value=undefined;files.value=[];devices.value=[];pending.value=[];await pair()}
async function open(row:FileRow){if(row.kind==="folder"){folder.value=row.path;return};await act(async()=>{const url=await householdFile(row.path);const a=document.createElement("a");a.href=url;a.download=row.display_name;a.rel="noreferrer";a.click()})}
async function createFolder(){await act(async()=>{await householdCall("folder_create",{name:newName.value,parent_path:folder.value});newName.value="";await refresh()})}
async function upload(event:Event){const picked=Array.from((event.target as HTMLInputElement).files??[]);await act(async()=>{
  for(const file of picked){
    const begin=await householdCall<{upload_id:string;target_path:string;chunk_size:number}>("upload_begin",{name:file.name,parent_path:folder.value,size:String(file.size),upload_token:householdNonce()});
    try{for(let offset=0;offset<file.size;){const chunk=new Uint8Array(await file.slice(offset,offset+Math.min(begin.chunk_size,4*1024*1024)).arrayBuffer());const reply=await householdCall<{next_offset:number}>("upload_write",{upload_id:begin.upload_id,offset:String(offset)},chunk);if(reply.next_offset!==offset+chunk.length)throw new Error("Upload offset did not match");offset=reply.next_offset;progress.value=`${file.name} · ${Math.round(offset/Math.max(file.size,1)*100)}%`}
      await householdCall("upload_complete",{upload_id:begin.upload_id,size:String(file.size),mime_type:file.type||"application/octet-stream"});
    }catch(e){try{await householdCall("upload_abort",{upload_id:begin.upload_id})}catch{}throw e}
  }progress.value="";await refresh();
})}
async function move(){if(!selected.value)return;await act(async()=>{await householdCall("object_move",{source_path:selected.value!.path,destination_parent:folder.value,name:rename.value});selected.value=undefined;await refresh()})}
async function remove(row:FileRow){await act(async()=>{await householdCall("object_trash",{path:row.path});await refresh()})}
async function restore(row:FileRow){await act(async()=>{await householdCall("trash_restore",{trash_path:row.trash_path??"",destination_parent:"/",name:row.display_name});trash.value=trash.value.filter(f=>f!==row)})}
async function purge(row:FileRow){if(!confirm(`Permanently delete ${row.display_name}?`))return;await act(async()=>{await householdCall("object_purge",{trash_path:row.trash_path??""});trash.value=trash.value.filter(f=>f!==row)})}
onMounted(async()=>{const stored=await loadHousehold();if(stored){await act(async()=>{const current=await householdCall<HouseholdBinding>("identity.get");await adopt(current)})}else await pair()});
onUnmounted(stopPairing);
</script>

<template>
  <main class="household-app">
    <header><a href="?household=1" class="brand">inoku <span>LifeDrive</span></a><span v-if="binding">{{binding.display_name}}’s drive</span></header>
    <p v-if="error" role="alert" class="notice">{{error}}</p>
    <section v-if="!binding" class="pair-card">
      <p class="eyebrow">YOUR FILES, YOUR OWN SPACE</p><h1>Bring your drive to this device.</h1>
      <p>Open <strong>Settings → My devices → Pair a browser</strong> on your phone. Scan this code and approve this browser.</p>
      <label>This browser’s name<input v-model="label" maxlength="80" autocomplete="off" :disabled="busy||qrReady"></label>
      <canvas v-show="qrReady" ref="qrCanvas" aria-label="Scan this pairing code with LifeDrive on your phone" style="max-width:100%;height:auto"></canvas>
      <p role="status">{{pairingStatus}}</p>
      <button :disabled="busy" @click="pair">{{busy?'Preparing code…':'Show a new code'}}</button>
      <p class="muted">Node setup and invitations for new people are handled in the mobile app. This tab receives its own removable session, valid for up to eight hours. Closing or reloading the page requires pairing again.</p>
    </section>
    <div v-else class="workspace">
      <nav aria-label="Drive navigation"><button v-for="item in ['files','trash','devices','profile']" :key="item" :aria-current="tab===item?'page':undefined" @click="show(item)">{{item==='devices'?'My devices':item}}</button></nav>
      <section v-if="tab==='files'">
        <div class="title-row"><h1>My files</h1><label class="file-button">Upload files<input type="file" multiple :disabled="busy" @change="upload"></label></div>
        <div class="actions"><button v-if="folder!=='/'" @click="folder=folder.slice(0,folder.lastIndexOf('/'))||'/'">← Up</button><span>{{folder}}</span><input v-model="newName" placeholder="New folder name"><button :disabled="busy||!newName" @click="createFolder">Create folder</button></div>
        <p v-if="progress" role="status">{{progress}}</p><p v-if="!children.length" class="empty">Your space is ready. Add a file or create a folder.</p>
        <ul class="rows"><li v-for="file in children" :key="file.path"><button class="file-name" @click="open(file)">{{file.kind==='folder'?'▣':'▤'}} {{file.display_name}}</button><span>{{file.kind==='folder'?'Folder':new Intl.NumberFormat().format(file.plaintext_size)+' bytes'}}</span><button @click="selected=file;rename=file.display_name">Rename</button><button @click="remove(file)">Trash</button></li></ul>
        <form v-if="selected" @submit.prevent="move"><label>Rename {{selected.display_name}}<input v-model="rename"></label><button :disabled="busy">Save</button><button type="button" @click="selected=undefined">Cancel</button></form>
      </section>
      <section v-if="tab==='trash'"><h1>Trash</h1><p v-if="!trash.length" class="empty">Nothing in Trash.</p><ul class="rows"><li v-for="file in trash" :key="file.trash_path"><span>{{file.display_name}}</span><button @click="restore(file)">Restore</button><button @click="purge(file)">Delete permanently</button></li></ul></section>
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
.household-app{max-width:1160px;margin:auto;padding:32px;color:#283c34;font:16px/1.6 system-ui;background:#f5f3ed;min-height:100vh}.household-app header,.title-row,.actions{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap}.brand{font-size:30px;font-weight:750;color:inherit;text-decoration:none}.brand span{font-size:14px;font-weight:500;margin-left:12px}.pair-card{max-width:600px;margin:72px auto;background:#fffdf8;border:1px solid #dfdfd4;border-radius:24px;padding:36px}.eyebrow{font-size:11px;letter-spacing:.15em;color:#657f60}.household-app h1{font-size:32px;line-height:1.2;margin-bottom:24px}.household-app label{display:block;margin:16px 0}.household-app input,.household-app textarea{display:block;width:100%;box-sizing:border-box;border:1px solid #cbd1c6;border-radius:9px;background:#fffdf8;padding:11px;font:inherit}.household-app button,.file-button{cursor:pointer;border:1px solid #bbc9b9;border-radius:9px;background:#e2eadc;color:#283c34;padding:9px 15px;font:inherit}.household-app button:disabled{opacity:.5;cursor:wait}.household-app button:focus-visible,.household-app input:focus-visible,.household-app textarea:focus-visible{outline:3px solid #7f9e6f;outline-offset:2px}.file-button input{display:none}.notice{padding:16px;background:#fbe8dc;border-radius:12px}.muted,.empty{color:#637065}.approval{background:#eaf0e4;padding:20px;margin:18px 0;border-radius:12px;display:flex;flex-wrap:wrap;align-items:center;gap:20px}.approval strong{font-family:monospace;font-size:24px}.workspace{display:grid;grid-template-columns:170px 1fr;gap:36px;margin-top:48px}.workspace nav{display:flex;flex-direction:column;gap:8px}.workspace nav button{text-align:left;text-transform:capitalize;background:transparent;border-color:transparent}.workspace nav button[aria-current]{background:#e2eadc}.rows{list-style:none;padding:0}.rows li{display:flex;align-items:center;gap:16px;border-bottom:1px solid #dcdfd3;padding:16px 0}.rows li>:first-child{flex:1}.rows small{display:block;color:#637065}.file-name{text-align:left;background:transparent!important;border:none!important}.empty{padding:48px 0}.secondary{display:block;margin-top:32px}.household-app form{max-width:500px}@media(max-width:700px){.household-app{padding:20px}.pair-card{margin:30px auto;padding:24px}.workspace{grid-template-columns:1fr;gap:16px}.workspace nav{flex-direction:row;flex-wrap:wrap}.rows li{flex-wrap:wrap}.rows li>:first-child{flex-basis:100%}}
</style>
