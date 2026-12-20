function quoted(s, r,i,c) {r="";for(i=1;i<=length(s);i++){c=substr(s,i,1);if(index("\\.^$|()[]{}*+?",c))r=r "\\";r=r c}return r}
BEGIN { RS="\034"; ORS="" }
{
 x=$0
 if (x !~ /<map[ >]/ || x !~ /<\/map>/) exit 2
 tag=(type=="delete" ? "string" : type)
 pat="<" tag "[[:space:]][^>]*name=\"" quoted(key) "\"[^>]*"
 if (type=="boolean") {pat=pat "/>";entry="<boolean name=\"" key "\" value=\"" value "\" />"}
 else {pat=pat ">[^<]*</string>";entry=(type=="delete" ? "" : "<string name=\"" key "\">" value "</string>")}
 if (match(x,pat)) x=substr(x,1,RSTART-1) entry substr(x,RSTART+RLENGTH)
 else if(type!="delete") sub(/<\/map>/,"    " entry "\n</map>",x)
 print x
}
