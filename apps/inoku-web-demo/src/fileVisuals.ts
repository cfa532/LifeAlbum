// How a file looks wherever it is listed: personal files, backups and shared drives share these.
import { FileArchive, FileAudio, FileCode2, FileImage, FileSpreadsheet, FileText, FileType2, FileVideo, File as FileIcon, FolderOpen, Presentation } from "lucide-vue-next";
import { t } from "./i18n";

export type Kind = "folder" | "image" | "audio" | "video" | "pdf" | "file";

// These containers need conversion before any web preview can play them.
// Check before creating a media URL or downloading bytes, on every preview surface.
export function unsupportedBrowserVideo(name:string,type=""):boolean{
  return /\.(avi|wmv|flv|mpg|mpeg|vob)$/i.test(name)||["video/avi","video/msvideo","video/x-msvideo","video/x-ms-wmv","video/x-flv","video/mpeg","video/dvd"].includes(type.split(";",1)[0]!.trim().toLowerCase());
}

export type FileVisual="folder"|"image"|"audio"|"video"|"pdf"|"word"|"sheet"|"presentation"|"archive"|"text"|"code"|"file";
function extensionOf(name:string){const dot=name.lastIndexOf(".");return dot>=0?name.slice(dot+1).toLowerCase():""}
export function fileVisual(name:string,kind:Kind,mimeType=""):FileVisual{
  const extension=extensionOf(name),mime=mimeType.toLowerCase();
  if(kind==="folder")return"folder";if(kind==="image")return"image";if(kind==="audio")return"audio";if(kind==="video")return"video";
  if(fileKind(name,mimeType)==="image")return"image";
  if(kind==="pdf"||extension==="pdf"||mime==="application/pdf")return"pdf";
  if(["doc","docx","docm","dot","dotx","odt","rtf"].includes(extension)||mime.includes("wordprocessingml")||mime.includes("msword"))return"word";
  if(["xls","xlsx","xlsm","ods","csv"].includes(extension)||mime.includes("spreadsheetml")||mime.includes("ms-excel"))return"sheet";
  if(["ppt","pptx","pptm","odp","key"].includes(extension)||mime.includes("presentationml")||mime.includes("ms-powerpoint"))return"presentation";
  if(["zip","rar","7z","tar","gz","bz2","xz"].includes(extension)||mime.includes("zip")||mime.includes("compressed"))return"archive";
  if(["txt","md","markdown","log"].includes(extension)||mime.startsWith("text/plain"))return"text";
  if(["json","xml","yaml","yml","html","css","js","jsx","ts","tsx","py","go","swift","kt","java","c","cpp","h"].includes(extension))return"code";
  return"file";
}
export function fileIcon(name:string,kind:Kind,mimeType=""){
  const visual=fileVisual(name,kind,mimeType);
  return visual==="folder"?FolderOpen:visual==="image"?FileImage:visual==="audio"?FileAudio:visual==="video"?FileVideo:visual==="pdf"?FileText:visual==="word"?FileType2:visual==="sheet"?FileSpreadsheet:visual==="presentation"?Presentation:visual==="archive"?FileArchive:visual==="code"?FileCode2:visual==="text"?FileText:FileIcon;
}
export function fileBadge(name:string,kind:Kind,mimeType=""){const visual=fileVisual(name,kind,mimeType);return visual==="pdf"?t("PDF"):visual==="word"?t("DOC"):visual==="sheet"?t("XLS"):visual==="presentation"?t("PPT"):visual==="archive"?t("ZIP"):visual==="text"?t("TXT"):visual==="code"?"</>":""}
export function fileVisualClass(name:string,kind:Kind,mimeType=""){return`file-visual-${fileVisual(name,kind,mimeType)}`}
// Match the native file-size formatters and the node's decimal GB storage limit.
export function formatSize(n:number){if(!n)return"0 B";const u=["B",t("KB"),t("MB"),t("GB"),t("TB"),t("PB")],x=Math.min(Math.floor(Math.log(n)/Math.log(1000)),u.length-1),v=n/1000**x;return`${v>=10||!x?v.toFixed(0):v.toFixed(1)} ${u[x]}`}
// Takes a name and MIME type rather than a File so a shared item, which arrives
// as a name only, is classified the same way as an upload.
export function fileKind(name:string,type=""):Kind{
  const extension=name.toLowerCase().split(".").pop()??"";
  if(type.startsWith("image/")||["jpg","jpeg","png","gif","webp","svg","bmp","avif","heic","heif","tif","tiff","arw","sr2","srf","dng","cr2","cr3","crw","nef","nrw","raf","orf","rw2","pef","srw","raw","rwl","3fr","fff","iiq","x3f","mos","kdc","dcr"].includes(extension))return"image";
  if(type.startsWith("audio/")||["mp3","m4a","aac","wav","ogg","flac","opus"].includes(extension))return"audio";
  if(type.startsWith("video/")||["mp4","mov","m4v","webm","avi","mkv","wmv","flv","mpg","mpeg","vob"].includes(extension))return"video";
  if(type==="application/pdf"||extension==="pdf")return"pdf";
  return"file";
}
