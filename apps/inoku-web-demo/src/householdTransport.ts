import { t } from "./i18n";
import { x25519 } from "@noble/curves/ed25519.js";
import { gcm } from "@noble/ciphers/aes.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { sha256 } from "@noble/hashes/sha2.js";
export function encode(bytes:Uint8Array){let s="";for(let i=0;i<bytes.length;i+=8192)s+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(s).replaceAll("+","-").replaceAll("/","_").replace(/=+$/,"");}
function decode(value:string){return Uint8Array.from(atob(value.replaceAll("-","+").replaceAll("_","/")),c=>c.charCodeAt(0));}
export function sealHousehold(node:string,serverKey:string,proof:unknown){
 const server=decode(serverKey);if(server.length!==32)throw new Error(t("The invitation has no valid node transport key."));
 const secret=x25519.utils.randomSecretKey(),pub=x25519.getPublicKey(secret),shared=x25519.getSharedSecret(secret,server);
 secret.fill(0);
 const salt=new Uint8Array(64);salt.set(pub);salt.set(server,32);
 const utf8=new TextEncoder(),aad=utf8.encode(node);
 const key=(direction:string)=>hkdf(sha256,shared,salt,utf8.encode(`lifedrive-transport/v1:${node}:${direction}`),32);
 const nonce=crypto.getRandomValues(new Uint8Array(12));
 const packet=JSON.stringify({key:encode(pub),nonce:encode(nonce),data:encode(gcm(key("request"),nonce,aad).encrypt(utf8.encode(JSON.stringify(proof))))});
 return {packet,open:(reply:{nonce:string;data:string})=>{
  const plain=gcm(key("response"),decode(reply.nonce),aad).decrypt(decode(reply.data));
  shared.fill(0);return JSON.parse(new TextDecoder().decode(plain));
 }};
}
