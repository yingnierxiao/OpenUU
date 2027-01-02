package ren.onekb.openuu

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/** SAF 负责本机文件授权；传输流复用 SDK，手机暂存文件有上限并在断开时取消清理。 */
class HiLinkaRemoteFiles(private val activity:Activity,private val handle:Long,private val valid:()->Boolean,private val status:(String)->Unit,private val onClosed:()->Unit={}) {
    companion object { const val UPLOAD_REQUEST=4302;const val DOWNLOAD_REQUEST=4303;private const val MAX_FILE=512L*1024*1024 }
    private val main=Handler(Looper.getMainLooper())
    private val io=Executors.newSingleThreadExecutor()
    @Volatile private var closed=false
    private var request=0L
    private var expected=0L
    private var root=""
    private var current=""
    private var pendingDownload=""
    @Volatile private var activeId=""
    private var temp:File?=null
    private var destination:Uri?=null
    private var dialog:AlertDialog?=null
    private fun live()=!closed&&valid()
    private fun error(message:String){if(live())status(message)}
    fun open(){send("get_roots","")}
    private fun send(op:String,path:String){
        if(!live())return
        expected=++request
        val code=OpenUUNativeBridge.nativeFsRequest(handle,JSONObject().put("req_id",expected).put("op",op).put("path",path).toString())
        if(code!=0)error("文件请求发送失败")
    }
    fun control(event:JSONObject){
        if(!live())return
        when(event.optString("type")){
            "fs_response"->{
                if(event.optLong("req_id")!=expected)return
                if(!event.optBoolean("ok")){error("远端拒绝文件操作："+event.optString("error").take(180));return}
                val value=event.optJSONObject("result_json")?:return
                when(event.optString("result_kind")){
                    "roots"->{root=value.optString("home_path");current=root;send("list_dir",root)}
                    "list_dir"->show(value)
                }
            }
            "fs_transfer_progress"->{
                if(event.optString("transfer_id")!=activeId)return
                if(event.optLong("total_bytes")>MAX_FILE||event.optLong("transferred_bytes")>MAX_FILE){OpenUUNativeBridge.nativeFsCancel(handle,activeId);error("文件超过 512 MiB 上限");clearTransfer();return}
                when(event.optInt("state",-1)){
                    0->{val file=temp;val uri=destination
                        if(file!=null&&uri!=null){
                            val ticket=activeId
                            io.execute{try{
                                check(!closed&&activeId==ticket)
                                file.inputStream().use{input->activity.contentResolver.openOutputStream(uri,"wt")!!.use{out->val buffer=ByteArray(64*1024);while(true){check(!closed&&activeId==ticket);val n=input.read(buffer);if(n<0)break;out.write(buffer,0,n)}}}
                                main.post{if(live()){status("文件已保存");clearTransfer();send("list_dir",current)}}
                            }catch(e:Exception){main.post{if(live()){error("保存失败，请重试");clearTransfer()}}}}
                        }else{status("文件上传完成");clearTransfer();send("list_dir",current)}
                    }
                    1,2->{val total=event.optLong("total_bytes");val done=event.optLong("transferred_bytes");status(if(total>0)"文件传输 ${((done.toDouble()/total)*100).toInt().coerceIn(0,100)}%" else  "文件传输中")}
                    3,4->{error(if(event.optInt("state")==4)"传输已取消" else  "传输失败："+event.optString("error").take(160));clearTransfer()}
                }
            }
        }
    }
    private fun show(value:JSONObject){
        current=value.optString("path");val parent=value.optString("parent_path")
        val entries=value.optJSONArray("entries")
        val items=(0 until minOf(entries?.length()?:0,1000)).map{entries!!.getJSONObject(it)}
        val labels=items.map{(if(it.optBoolean("is_dir"))"▸ " else  "↓ ")+it.optString("name")}
        dialog?.dismiss()
        dialog=AlertDialog.Builder(activity).setTitle("文件传输 · 专用目录").setMessage(null as String?)
            .setItems(labels.toTypedArray()){_,index->
                if(!live())return@setItems
                val item=items[index]
                if(item.optBoolean("is_dir"))send("list_dir",item.getString("path"))else{
                    if(item.optLong("size")>MAX_FILE){error("单个文件上限为 512 MiB");return@setItems}
                    if(activeId.isNotEmpty()){error("请先完成当前传输");return@setItems}
                    pendingDownload=item.getString("path")
                    activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE,item.optString("name")),DOWNLOAD_REQUEST)
                }
            }
            .setPositiveButton(if(activeId.isEmpty())"上传文件" else  "取消传输"){_,_->
                if(!live())return@setPositiveButton
                if(activeId.isNotEmpty()){OpenUUNativeBridge.nativeFsCancel(handle,activeId);clearTransfer();return@setPositiveButton}
                activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"),UPLOAD_REQUEST)
            }
            .setNeutralButton(if(current!=root&&parent.isNotEmpty())"上一级" else  "刷新"){_,_->if(live())send("list_dir",if(current!=root&&parent.isNotEmpty())parent else current)}
            .setNegativeButton("关闭"){_,_->close();onClosed()}.setOnCancelListener{close();onClosed()}.create().also{it.show()}
    }
    fun result(code:Int,result:Int,data:Intent?):Boolean{
        if(code!=UPLOAD_REQUEST&&code!=DOWNLOAD_REQUEST)return false
        val uri=data?.data
        if(!live()||result!=Activity.RESULT_OK||uri==null){pendingDownload="";return true}
        if(activeId.isNotEmpty()){error("已有文件正在传输");return true}
        activeId=UUID.randomUUID().toString()
        val id=activeId
        val file=File(activity.cacheDir,"hilinka-transfer-$id.tmp");temp=file
        if(code==DOWNLOAD_REQUEST){
            destination=uri
            check(OpenUUNativeBridge.nativeFsDownload(handle,++request,id,pendingDownload,file.absolutePath)==0){"下载请求发送失败"};pendingDownload=""
        }else{
            val target=current
            io.execute{try{
                val name=activity.contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE),null,null,null)?.use { c->
                    if(c.moveToFirst()){
                        val size=c.getColumnIndex(OpenableColumns.SIZE);if(size>=0&&!c.isNull(size))require(c.getLong(size)<=MAX_FILE){"文件过大"}
                        c.getString(c.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME))
                    }else null
                }?:"upload.bin"
                require(name.isNotBlank()&&name.length<=255&&!name.any{it=='/'||it=='\\'||it=='\u0000'}&&name!="."&&name!="..")
                activity.contentResolver.openInputStream(uri)!!.use{input->file.outputStream().use{out->
                    val buffer=ByteArray(64*1024);var total=0L
                    while(true){check(!closed&&activeId==id);val n=input.read(buffer);if(n<0)break;total+=n;require(total<=MAX_FILE);out.write(buffer,0,n)}
                }}
                main.post{if(live()&&activeId==id){
                    val sep=if(target.contains('\\'))"\\" else  "/"
                    val remote=target.trimEnd('/','\\')+sep+name
                    if(OpenUUNativeBridge.nativeFsUpload(handle,id,file.absolutePath,remote)!=0){error("上传请求发送失败");clearTransfer()}
                }else file.delete()}
            }catch(e:Exception){file.delete();main.post{if(live()){error("文件读取失败或超过 512 MiB 上限");clearTransfer()}}}}
        }
        return true
    }
    private fun clearTransfer(){temp?.delete();temp=null;destination=null;activeId=""}
    fun close(){if(closed)return;closed=true;dialog?.dismiss();dialog=null;if(activeId.isNotEmpty())OpenUUNativeBridge.nativeFsCancel(handle,activeId);io.shutdownNow();clearTransfer()}
}
