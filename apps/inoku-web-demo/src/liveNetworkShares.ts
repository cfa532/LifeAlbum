import { householdCall } from "./householdClient";
import { randomId, runPublic, sharePasswordDigest, viewerToken, type ShareRecordRemote } from "./leitherClient";
import type { NetworkEntry, NetworkSource } from "./networkDrives";
import { t } from "./i18n";

export async function createNetworkShare(id:string,path:string,kind:string,expiresAt:string,maxViewers:number,password:string) {
 const token=randomId(24);
 return householdCall<{share:ShareRecordRemote}>("network.share_create",{id,path,kind,token,expires_at:expiresAt,max_viewers:String(maxViewers),password_hash:password?sharePasswordDigest(token,password):""});
}
export function liveShareError(error:unknown):string {
 const message=error instanceof Error?error.message:"";
 return message.includes("expired")?t("This share link has expired."):
 message.includes("exhausted")?t("This share link has reached its viewer limit."):
 message.includes("password")?t("That password is incorrect. Passwords are case-sensitive."):
 message.includes("not_found")?t("This share link is no longer available."):
 message.includes("changed")?t("The file changed. Refresh the folder and download again."):
 message.includes("lifedrive.share.busy")?t("This shared drive is busy. Try again in a moment."):
 t("The network drive is unavailable. Check that the node and drive are online.");
}
// The node reads at most 4 MiB of a network file per call (maxNetworkRead).
const SHARE_READ=4*1024*1024;
export function liveShareClient(token:string,password:string):NetworkSource&{stat(path:string,signal?:AbortSignal):Promise<{folder:boolean;size:number;version:string}>;download(entry:NetworkEntry,signal?:AbortSignal):Promise<{ticket:string;name:string}>} {
 const viewer=viewerToken(),password_hash=password?sharePasswordDigest(token,password):"";
 async function call<T>(op:string,values:Record<string,string>={},signal?:AbortSignal):Promise<T> {
  return runPublic<T>("network_share",{op,token,viewer,password_hash,...values},[],signal);
 }
 return {
  // A ticket for the node's HTTPS download relay; refused while the node has none.
  download(entry:NetworkEntry,signal?:AbortSignal){
   return call<{ticket:string;name:string}>("download",{path:entry.path,version:entry.folder?"":entry.version},signal);
  },
  async stat(path:string,signal?:AbortSignal){return call<{folder:boolean;size:number;version:string}>("stat",{path},signal)},
  async browse(path:string,signal?:AbortSignal){return (await call<{entries:NetworkEntry[]}>("browse",{path},signal)).entries},
  async read(entry:NetworkEntry,offset:number,count:number,signal?:AbortSignal):Promise<Uint8Array<ArrayBuffer>> {
   const length=Math.min(count,SHARE_READ,entry.size-offset);
   const reply=await call<{data:string;size:number}>("read",{path:entry.path,version:entry.version,offset:String(offset),count:String(length)},signal);
   const binary=atob(reply.data),part=Uint8Array.from(binary,c=>c.charCodeAt(0));
   if(reply.size!==entry.size||part.length!==length)throw new Error("lifedrive.share.changed");
   return part;
  },
  chunk:()=>SHARE_READ,
 };
}
