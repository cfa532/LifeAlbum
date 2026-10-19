import { householdCall } from "./householdClient";
import { randomId, runPublic, sharePasswordDigest, viewerToken, type ShareRecordRemote } from "./leitherClient";
import type { NetworkEntry } from "./networkDrives";
import { nodeUrl, LIFEDRIVE_APP_ID, LIFEDRIVE_APP_VERSION } from "./leitherRuntime";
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
 t("The network drive is unavailable. Check that the node and drive are online.");
}
export function liveShareClient(token:string,password:string) {
 const viewer=viewerToken(),password_hash=password?sharePasswordDigest(token,password):"";
 async function call<T>(op:string,values:Record<string,string>={},signal?:AbortSignal):Promise<T> {
  return runPublic<T>("network_share",{op,token,viewer,password_hash,...values},[],signal);
 }
 return {
  async download(entry:NetworkEntry,signal?:AbortSignal){
   const result=await call<{ticket:string;name:string;url?:string}>("download",{path:entry.path,version:entry.folder?"":entry.version},signal);
   // Prefer the node's native attachment endpoint. Older node deployments can
   // bridge the same bounded stream through Leither's HTTP entry, never JS.
   const url=new URL(result.url||`${nodeUrl()}/entry`);
   if(url.protocol!=="http:"&&url.protocol!=="https:")throw new Error("Invalid download address");
   if(!result.url){
    url.searchParams.set("aid",LIFEDRIVE_APP_ID);url.searchParams.set("ver",LIFEDRIVE_APP_VERSION);
    url.searchParams.set("entry","network_share_download");url.searchParams.set("api_version","1");url.searchParams.set("ticket",result.ticket);
   }
   return {url:url.href,name:result.name};
  },
  async stat(path:string,signal?:AbortSignal){return call<{folder:boolean;size:number;version:string}>("stat",{path},signal)},
  async browse(path:string,signal?:AbortSignal){return (await call<{entries:NetworkEntry[]}>("browse",{path},signal)).entries},
  async read(entry:NetworkEntry,offset:number,count:number,signal?:AbortSignal):Promise<Uint8Array<ArrayBuffer>> {
   const length=Math.min(count,4*1024*1024,entry.size-offset);
   const reply=await call<{data:string;size:number}>("read",{path:entry.path,version:entry.version,offset:String(offset),count:String(length)},signal);
   const binary=atob(reply.data),part=Uint8Array.from(binary,c=>c.charCodeAt(0));
   if(reply.size!==entry.size||part.length!==length)throw new Error("lifedrive.share.changed");
   return part;
  }
 };
}
