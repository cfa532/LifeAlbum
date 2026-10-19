import { householdCall } from "./householdClient";
import { randomId, runPublic, sharePasswordDigest, viewerToken, type ShareRecordRemote } from "./leitherClient";
import type { NetworkEntry } from "./networkDrives";
import { nodeUrl } from "./leitherRuntime";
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
   const result=await call<{ticket:string;name:string;port:number}>("download",{path:entry.path,version:entry.folder?"":entry.version},signal);
   // The node's tus-server relays the stream on its own port, on the host this
   // page already reached the node at. Nothing passes through JavaScript.
   const url=new URL(nodeUrl());
   if(url.protocol!=="http:"&&url.protocol!=="https:"||!Number.isInteger(result.port)||result.port<1||result.port>65535)throw new Error("Invalid download address");
   url.port=String(result.port);url.pathname=`/lifedrive/download/${encodeURIComponent(result.ticket)}`;url.search="";url.hash="";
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
