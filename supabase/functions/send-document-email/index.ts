import { createClient } from "npm:@supabase/supabase-js@2";
import { PDFDocument, StandardFonts, rgb } from "npm:pdf-lib@1.17.1";
const CORS={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, x-client-info, apikey, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(body:Record<string,unknown>,status=200)=>new Response(JSON.stringify(body),{status,headers:{...CORS,"Content-Type":"application/json"}});
const env=(name:string)=>(Deno.env.get(name)??"").trim();
const MAX_REQUEST_BYTES=128_000, PAGE_W=595.28, PAGE_H=841.89, MARGIN=42;
const clean=(v:unknown)=>String(v??"").normalize("NFKD").replace(/[^\x20-\x7E]/g,"?").replace(/\s+/g," ").trim();
const round2=(v:number)=>Math.round((v+Number.EPSILON)*100)/100;
const money=(v:number,c:string)=>c+round2(v).toFixed(2);
const dateText=(v:unknown)=>{if(!v)return"";const d=new Date(String(v));return Number.isNaN(d.getTime())?clean(v):d.toISOString().slice(0,10)};
async function readJsonBody(request:Request):Promise<Record<string,unknown>>{
 const n=Number(request.headers.get("content-length")??0);if(Number.isFinite(n)&&n>MAX_REQUEST_BYTES)throw new Error("Request body is too large");
 if(!request.body)throw new Error("Request body is required");const reader=request.body.getReader(),chunks:Uint8Array[]=[];let total=0;
 while(true){const{done,value}=await reader.read();if(done)break;total+=value.byteLength;if(total>MAX_REQUEST_BYTES){await reader.cancel();throw new Error("Request body is too large")}chunks.push(value)}
 const bytes=new Uint8Array(total);let offset=0;for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length}
 const parsed:unknown=JSON.parse(new TextDecoder().decode(bytes));if(!parsed||typeof parsed!=="object"||Array.isArray(parsed))throw new Error("JSON body must be an object");return parsed as Record<string,unknown>;
}
function wrapText(value:unknown,font:any,size:number,maxWidth:number):string[]{
 const words=clean(value).split(" ").filter(Boolean),lines:string[]=[];let line="";
 for(const word of words){const candidate=line?line+" "+word:word;if(font.widthOfTextAtSize(candidate,size)<=maxWidth||!line)line=candidate;else{lines.push(line);line=word}}
 if(line)lines.push(line);return lines;
}
export async function renderDocumentPdf(doc:Record<string,any>,customer:Record<string,any>,settings:Record<string,any>) {
 const pdf=await PDFDocument.create();const kind=clean(doc.kind).toLowerCase(),title=kind==="quote"?"QUOTE":"INVOICE";
 pdf.setTitle(title+" "+clean(doc.number));pdf.setSubject("STEADYFIX financial document");pdf.setCreator("STEADYFIX CMMS");
 const regular=await pdf.embedFont(StandardFonts.Helvetica),bold=await pdf.embedFont(StandardFonts.HelveticaBold);
 const layout=clean((kind==="quote"?settings.quote_layout:settings.invoice_layout)||settings.doc_layout||"classic").toLowerCase();
 const isModern=layout==="modern",isMinimal=layout==="minimal",isBold=layout==="bold";
 const ink=rgb(.12,.16,.20),muted=rgb(.38,.42,.46),lineColor=rgb(.83,.85,.87),background=isMinimal?rgb(1,1,1):rgb(.96,.97,.98);
 const hex=isMinimal?"111111":(/^#[0-9a-f]{6}$/i.test(settings.doc_color??"")?settings.doc_color.slice(1):"1B2831");
 const accent=rgb(parseInt(hex.slice(0,2),16)/255,parseInt(hex.slice(2,4),16)/255,parseInt(hex.slice(4,6),16)/255);
 const currency=clean(doc.currency||settings.currency||"R"),pages:any[]=[];let page:any,y=0;
 const addPage=()=>{page=pdf.addPage([PAGE_W,PAGE_H]);pages.push(page);y=PAGE_H-MARGIN};
 const draw=(v:unknown,x:number,yy:number,size=9,font:any=regular,color:any=ink)=>{const s=clean(v);if(s)page.drawText(s,{x,y:yy,size,font,color,maxWidth:PAGE_W-MARGIN*2})};
 const ensure=(height:number)=>{if(y-height<MARGIN+40)addPage()};
 const paragraph=(v:unknown,x:number,width:number,size=8.5,step=12,font:any=regular,color:any=ink)=>{for(const line of wrapText(v,font,size,width)){if(y<MARGIN+50)addPage();draw(line,x,y,size,font,color);y-=step}};
 addPage();
 const headerText=isModern?rgb(1,1,1):ink,headerMuted=isModern?rgb(.94,.95,.96):muted;
 if(isModern)page.drawRectangle({x:0,y:PAGE_H-150,width:PAGE_W,height:150,color:accent});
 draw(settings.label||"STEADYFIX",MARGIN,y,17,bold,isModern?headerText:accent);y-=16;
 if(settings.subtitle){draw(settings.subtitle,MARGIN,y,8,regular,headerMuted);y-=12}
 for(const v of [settings.address,settings.postal_address,settings.phone,settings.email,settings.website,settings.vat_no?"VAT: "+settings.vat_no:"",settings.reg_no?"Registration: "+settings.reg_no:""])if(v)paragraph(v,MARGIN,250,8,10,regular,headerMuted);
 const logo=typeof settings.logo==="string"?settings.logo:"";
 if(logo.startsWith("data:image/")){try{const match=logo.match(/^data:image\/(png|jpeg|jpg);base64,([A-Za-z0-9+/=]+)$/i);if(match&&match[2].length<350000){const bytes=Uint8Array.from(atob(match[2]),c=>c.charCodeAt(0));const img=match[1].toLowerCase()==="png"?await pdf.embedPng(bytes):await pdf.embedJpg(bytes);const scale=Math.min(125/img.width,58/img.height,1);page.drawImage(img,{x:PAGE_W-MARGIN-img.width*scale,y:PAGE_H-MARGIN-img.height*scale,width:img.width*scale,height:img.height*scale})}}catch{/* optional logo */}}
 y-=10;page.drawLine({start:{x:MARGIN,y},end:{x:PAGE_W-MARGIN,y},thickness:isMinimal ? .6 : 1.4,color:isModern?lineColor:accent});y-=28;
 const number=clean(doc.number),titleSize=isBold?23:21;
 if(isBold){page.drawRectangle({x:MARGIN-4,y:y-8,width:PAGE_W-MARGIN*2+8,height:38,color:accent});draw(title,MARGIN,y,titleSize,bold,rgb(1,1,1));draw(number,PAGE_W-MARGIN-bold.widthOfTextAtSize(number,12),y+2,12,bold,rgb(1,1,1));}
 else{draw(title,MARGIN,y,titleSize,bold,accent);draw(number,PAGE_W-MARGIN-bold.widthOfTextAtSize(number,12),y+2,12,bold)}
 y-=25;
 const leftX=MARGIN,rightX=PAGE_W/2+12,blockTop=y;
 draw(kind==="quote"?"PREPARED FOR":"BILL TO",leftX,y,7,bold,muted);draw("DOCUMENT DETAILS",rightX,y,7,bold,muted);y-=15;
 const customerLines=[customer.name||doc.customer_name,customer.contact_person?"Attn: "+customer.contact_person:"",customer.address,customer.physical_address,[customer.phone,customer.mobile].filter(Boolean).join(" / "),customer.email,customer.vat_no?"VAT: "+customer.vat_no:""].filter(Boolean);
 let customerY=y;for(const item of customerLines)for(const line of wrapText(item,regular,8.5,220)){draw(line,leftX,customerY,8.5);customerY-=12}
 const details=[["Issue date",dateText(doc.issue_date||doc.created_at)],[kind==="quote"?"Valid until":"Due date",dateText(doc.due_date)],["Reference",doc.reference],["Sales representative",doc.sales_rep]].filter(r=>r[1]);
 let detailY=y;for(const row of details){draw(row[0]+":",rightX,detailY,8,bold,muted);draw(row[1],rightX+82,detailY,8);detailY-=13}
 y=Math.min(customerY,detailY,blockTop-54)-14;page.drawLine({start:{x:MARGIN,y},end:{x:PAGE_W-MARGIN,y},thickness:.6,color:lineColor});y-=18;
 const col={desc:MARGIN+8,qty:345,unit:390,disc:455,total:510};
 page.drawRectangle({x:MARGIN,y:y-7,width:PAGE_W-MARGIN*2,height:23,color:background});
 draw("DESCRIPTION",col.desc,y,7,bold,muted);draw("QTY",col.qty,y,7,bold,muted);draw("UNIT",col.unit,y,7,bold,muted);draw("DISC",col.disc,y,7,bold,muted);draw("TOTAL",col.total,y,7,bold,muted);y-=25;
 const items=Array.isArray(doc.lines)?doc.lines:[],vatRate=Number(doc.vat_rate)||0,discountPct=Number(doc.discount_pct)||0;let subtotal=0;
 for(const item of items){const qty=Number(item.q)||0,unit=Number(item.p)||0,disc=Number(item.x)||0,amount=round2(qty*unit*(1-disc/100));subtotal+=amount;const lines=wrapText(item.d||item.description||"Item",regular,8.5,275);ensure(Math.max(28,lines.length*11+10));for(const line of lines){draw(line,col.desc,y,8.5);y-=11}const yy=y+(lines.length-1)*11;draw(String(qty),col.qty,yy,8);draw(money(unit,currency),col.unit,yy,8);draw(disc?String(disc)+"%":"-",col.disc,yy,8);draw(money(amount,currency),col.total,yy,8);y-=6;page.drawLine({start:{x:MARGIN,y},end:{x:PAGE_W-MARGIN,y},thickness:.35,color:lineColor});y-=12}
 subtotal=round2(subtotal);const discountAmount=round2(subtotal*discountPct/100),taxable=round2(subtotal-discountAmount),vatAmount=round2(taxable*vatRate/100),computed=round2(taxable+vatAmount);
 const total=Number.isFinite(Number(doc.total))?Number(doc.total):computed,paid=Math.max(0,Number(doc.paid_amount)||0),balance=round2(Math.max(0,total-paid));
 ensure(116);const tx=PAGE_W-MARGIN-180;
 const totals:any[]=[["Subtotal",money(subtotal,currency)]];if(discountPct)totals.push(["Document discount ("+discountPct+"%)","-"+money(discountAmount,currency)]);
 totals.push(["VAT ("+vatRate+"%)",money(vatAmount,currency)],["Total",money(total,currency)]);
 if(kind==="invoice")totals.push(["Paid to date",money(paid,currency)],["Balance due",money(balance,currency)]);
 for(const row of totals){const emph=row[0]==="Total"||row[0]==="Balance due",size=emph?9.5:8.5;draw(row[0],tx,y,size,emph?bold:regular,emph?accent:ink);draw(row[1],PAGE_W-MARGIN-regular.widthOfTextAtSize(row[1],size),y,size,emph?bold:regular,emph?accent:ink);y-=emph?17:14}
 if(kind==="invoice"&&settings.bank){ensure(35);y-=5;draw("PAYMENT DETAILS",MARGIN,y,7,bold,muted);y-=12;paragraph(settings.bank,MARGIN,PAGE_W-MARGIN*2,8,11)}
 if(doc.notes){ensure(35);y-=7;draw("NOTES / TERMS",MARGIN,y,7,bold,muted);y-=12;paragraph(doc.notes,MARGIN,PAGE_W-MARGIN*2,8,11)}
 pages.forEach((p,i)=>p.drawText("STEADYFIX  |  "+title+" "+number+"  |  Page "+(i+1)+" of "+pages.length,{x:MARGIN,y:20,size:7,font:regular,color:muted}));
 return await pdf.save();
}
if (import.meta.main) Deno.serve(async(request:Request)=>{
 if(request.method==="OPTIONS")return new Response("ok",{headers:CORS});if(request.method!=="POST")return json({error:"Method not allowed"},405);
 const authorization=request.headers.get("Authorization");if(!authorization?.startsWith("Bearer "))return json({error:"Authentication required"},401);
 const supabaseUrl=env("SUPABASE_URL"),anonKey=env("SUPABASE_ANON_KEY"),resendKey=env("RESEND_API_KEY"),from=env("DOCUMENT_EMAIL_FROM");
 if(!supabaseUrl||!anonKey)return json({error:"Supabase function configuration is incomplete"},500);
 if(!resendKey||!from)return json({error:"Document email is not configured. Set RESEND_API_KEY and DOCUMENT_EMAIL_FROM."},503);
 let body:Record<string,unknown>;try{body=await readJsonBody(request)}catch(error){const msg=error instanceof Error?error.message:"Invalid JSON body";return json({error:msg==="Request body is too large"?msg:"Invalid JSON body"},msg==="Request body is too large"?413:400)}
 const documentId=String(body.document_id??""),requestedSiteId=body.site_id==null?null:String(body.site_id);
 const recipient=String(body.recipient??"").trim().toLowerCase(),subject=String(body.subject??"").trim().slice(0,180),message=String(body.text??"").trim().slice(0,5000);
 const filename=String(body.filename??"STEADYFIX-document.pdf").replace(/[^a-zA-Z0-9._-]/g,"_").slice(0,120);
 const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
 if(!uuid.test(documentId))return json({error:"A valid document id is required"},400);
 if(requestedSiteId!==null&&!uuid.test(requestedSiteId))return json({error:"A valid site id is required"},400);
 if(!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(recipient))return json({error:"A valid recipient email is required"},400);
 if(!subject||!message)return json({error:"Email subject and message are required"},400);
 if("pdf_base64" in body)return json({error:"Client-supplied PDF attachments are not accepted; the PDF is rendered from authorised records"},400);
 const supabase=createClient(supabaseUrl,anonKey,{global:{headers:{Authorization:authorization}},auth:{persistSession:false,autoRefreshToken:false}});
 const{data:authData,error:authError}=await supabase.auth.getUser();if(authError||!authData.user)return json({error:"Invalid or expired session"},401);
 const{data:profile,error:profileError}=await supabase.from("profiles").select("company_id,active,role").eq("id",authData.user.id).maybeSingle();
 if(profileError||!profile?.company_id||profile.active===false)return json({error:"Active company profile not found"},403);
 if(!["owner","manager"].includes(profile.role))return json({error:"Only company owners and managers can email financial documents"},403);
 let query=supabase.from("documents").select("*").eq("id",documentId).eq("company_id",profile.company_id).in("kind",["quote","invoice"]);
 query=requestedSiteId===null?query.is("site_id",null):query.eq("site_id",requestedSiteId);
 const{data:document,error:documentError}=await query.maybeSingle();
 if(documentError||!document)return json({error:"Document unavailable for this company or selected site"},404);
 const{data:siteAllowed,error:siteError}=await supabase.rpc("auth_site_ok",{sid:document.site_id});
 if(siteError||siteAllowed!==true)return json({error:"You do not have access to this document site"},403);
 const{data:customer,error:customerError}=await supabase.from("customers").select("*").eq("id",document.customer_id).eq("company_id",profile.company_id).maybeSingle();
 if(customerError||!customer?.email||String(customer.email).trim().toLowerCase()!==recipient)return json({error:"Recipient must match the email address saved on this document's customer record"},403);
 const{data:settings,error:settingsError}=await supabase.from("company_settings").select("*").eq("company_id",profile.company_id).maybeSingle();
 if(settingsError)return json({error:"Company document settings could not be loaded"},500);
 let pdfBytes:Uint8Array;try{pdfBytes=await renderDocumentPdf(document,customer,settings??{})}catch(error){console.error("STEADYFIX server PDF render failed",error);return json({error:"The document could not be rendered from the authorised company records"},500)}
 if(pdfBytes.byteLength<1500||pdfBytes.byteLength>8_000_000)return json({error:"The generated PDF is outside the supported size limit"},500);
 const pdfBase64=btoa(Array.from(pdfBytes,b=>String.fromCharCode(b)).join(""));
 const attachmentName=filename.toLowerCase().endsWith(".pdf")?filename:filename+".pdf";
 const providerPayload={from,to:[recipient],subject,text:message,attachments:[{filename:attachmentName,content:pdfBase64}]};
 const canonicalRequest=JSON.stringify(providerPayload),digest=await crypto.subtle.digest("SHA-256",new TextEncoder().encode(canonicalRequest));
 const idempotencyKey=Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,"0")).join("");
 const response=await fetch("https://api.resend.com/emails",{method:"POST",headers:{Authorization:"Bearer "+resendKey,"Content-Type":"application/json","Idempotency-Key":idempotencyKey},body:canonicalRequest});
 const providerBody=await response.json().catch(()=>({}));
 if(!response.ok){console.error("Resend document email failed",response.status,providerBody);return json({error:"The email provider rejected the message. Check the sender domain and provider configuration."},502)}
 return json({sent:true,provider_id:providerBody.id??null,attachment_source:"server-rendered-authorised-document"});
});
