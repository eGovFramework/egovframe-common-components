<%
 /**
  * @Class Name : EgovBlogUpdt.jsp
  * @Description : EgovBlogUpdt 화면
  * @Modification Information
  * @
  * @  수정일             수정자                   수정내용
  * @ -------    --------    ---------------------------
  * @ 2009.02.01   박정규              최초 생성
  *   2016.06.13   김연호              표준프레임워크 v3.6 개선
  *  @author 공통서비스팀 
  *  @since 2009.02.01
  *  @version 1.0
  *  @see
  *  
  */
%>
<%@ page language="java" contentType="text/html; charset=UTF-8" %>
<%@ taglib prefix="c" uri="http://java.sun.com/jsp/jstl/core" %>
<%@ taglib prefix="fn" uri="http://java.sun.com/jsp/jstl/functions" %>
<%@ taglib prefix="spring" uri="http://www.springframework.org/tags" %>
<%@ taglib prefix="form" uri="http://www.springframework.org/tags/form" %>
<%@ taglib prefix="validator" uri="http://www.springmodules.org/tags/commons-validator" %>
<c:set var="pageTitle"><spring:message code="comCopBlog.blogMasterVO.title"/></c:set>
<!DOCTYPE html>
<html>
<head>
<title>${pageTitle } <spring:message code="title.update" /></title><!-- 블로그 수정 -->
<meta http-equiv="content-type" content="text/html; charset=utf-8">
<link type="text/css" rel="stylesheet" href="<c:url value='/css/egovframework/com/com.css' />">
<script type="text/javascript" src="<c:url value="/validator.do"/>"></script>
<validator:javascript formName="blogMasterVO" staticJavascript="false" xhtml="true" cdata="false"/>
<c:set var="updtYes"><spring:message code="comCopBlog.blogMasterVO.updt.yes" /></c:set>
<script type="text/javascript">
/* ********************************************************
 * 초기화
 ******************************************************** */
function fn_egov_init(){
	// 첫 입력란에 포커스..
	var form = document.getElementById("blogMasterVO");
	(form.blogNm || form.useAt).focus();
}
/* ********************************************************
 * 저장처리화면
 ******************************************************** */
function fn_egov_updt_blog(form, blogId){
	<%-- 관리자는 사용여부만 바꾸므로 블로그명·소개 입력 검사를 하지 않는다 --%>
	if (${useAtOnly ? 'false' : 'true'} && !validateBlogMasterVO(form)) {		 			
		return false;		
	} else {
		if(confirm("<spring:message code="common.update.msg" />")){	
			form.submit();	
		}					
	}	
}
/* ********************************************************
 * 목록 으로 가기
 ******************************************************** */
function fn_egov_inqire_bloglist() {
	blogMasterVO.action = "<c:url value='/cop/bbs/selectBlogList.do'/>";
	blogMasterVO.submit();	
}
</script>
</head>
<body onLoad="fn_egov_init();">

<!-- javascript warning tag  -->
<noscript class="noScriptTitle"><spring:message code="common.noScriptTitle.msg" /></noscript>

<!-- 상단타이틀 -->
<form:form modelAttribute="blogMasterVO" action="${pageContext.request.contextPath}/cop/bbs/updateBlogMaster.do" method="post" onSubmit="fn_egov_updt_blog(document.forms[0]); return false;">  
<div class="wTableFrm">
	<h2>${pageTitle} <spring:message code="title.update" /></h2><!-- 블로그 수정 -->

	<!-- 수정폼 -->
	<table class="wTable" summary="<spring:message code="common.summary.update" arguments="${pageTitle}" />">
	<caption>${pageTitle} <spring:message code="title.update" /></caption>
	<colgroup>
		<col style="width: 16%;"><col style="width: ;">
	</colgroup>
	<tbody>
		<!-- 입력 -->
		<c:set var="inputTxt"><spring:message code="input.input" /></c:set>
		<!-- 블로그명 -->
		<c:set var="title"><spring:message code="comCopBlog.blogMasterVO.updt.blogNm"/> </c:set>
		<tr>
			<th><label for="blogNm">${title} <span class="pilsu">*</span></label></th>
			<td class="left">
			    <c:choose>
			    <c:when test="${useAtOnly}"><c:out value="${blogMasterVO.blogNm}"/></c:when>
			    <c:otherwise>
			    <form:input path="blogNm" title="${title} ${inputTxt }" size="70" maxlength="70" />
   				<div><form:errors path="blogNm" cssClass="error" /></div>
			    </c:otherwise>
			    </c:choose>
			</td>
		</tr>
		<!-- 블로그 소개내용 -->
		<c:set var="title"><spring:message code="comCopBlog.blogMasterVO.updt.blogIntrcn"/> </c:set>
		<tr>
			<th><label for="blogIntrcn">${title} <span class="pilsu">*</span></label></th>
			<td class="nopd">
				<c:choose>
				<c:when test="${useAtOnly}"><span style="white-space:pre-line"><c:out value="${blogMasterVO.blogIntrcn}"/></span></c:when>
				<c:otherwise>
				<form:textarea path="blogIntrcn" title="${title} ${inputTxt}" cols="300" rows="20"/>   
				<div><form:errors path="blogIntrcn" cssClass="error" /></div>
				</c:otherwise>
				</c:choose>
			</td>
		</tr>
		
		<!-- 사용여부 -->
		<c:set var="title"><spring:message code="comCopBlog.blogMasterVO.updt.useAt"/> </c:set>
		<tr>
			<th><label for="useAt">${title } </label></th>
			<td class="left">
				<form:select path="useAt" title="${title} ${inputTxt }" cssClass="txt">
					<form:option value="Y" label="${updtYes}" />
	  		   		<form:option value='N'><spring:message code='comCopBlog.blogMasterVO.updt.no'/></form:option>
				</form:select>
				<div><form:errors path="useAt" cssClass="error" /></div>
				<c:if test="${useAtOnly}"><div><spring:message code="comCopBlog.blogMasterVO.updt.useAtOnly" /></div></c:if>
			</td>
		</tr>
		
	</tbody>
	</table>

	<!-- 하단 버튼 -->
	<div class="btn">
		<input type="submit" class="s_submit" value="<spring:message code="button.update" />" title="<spring:message code="button.update" /> <spring:message code="input.button" />" /><!-- 수정 -->
		<span class="btn_s"><a href="<c:url value='/cop/bbs/selectBlogList.do' />"  title="<spring:message code="button.list" /> <spring:message code="input.button" />"><spring:message code="button.list" /></a></span><!-- 목록 -->
	</div><div style="clear:both;"></div>
	
</div>

<input name="blogId" type="hidden" value="<c:out value="${blogMasterVO.blogId}"/>">
</form:form>

</body>
</html>
