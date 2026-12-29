<%
 /**
  * @Class Name : EgovEntrprsPasswordUpdt.jsp
  * @Description : 기업회원 암호수정 JSP
  * @Modification Information
  * @
  * @  수정일         수정자                   수정내용
  * @ -------    --------    ---------------------------
  * @ 2009.04.02    조재영          최초 생성
  *
  *  @author 공통서비스 개발팀 조재영
  *  @since 2009.04.02
  *  @version 1.0
  *  @see
  *  
  */
%>
<%@ page language="java" contentType="text/html; charset=UTF-8" %>
<%@ taglib prefix="c" uri="http://java.sun.com/jsp/jstl/core" %>
<%@ taglib prefix="ui" uri="http://egovframework.gov/ctl/ui" %>
<%@ taglib prefix="fn" uri="http://java.sun.com/jsp/jstl/functions" %>
<%@ taglib prefix="fmt" uri="http://java.sun.com/jsp/jstl/fmt" %>
<%@ taglib prefix="spring" uri="http://www.springframework.org/tags" %>
<%@ taglib prefix="form" uri="http://www.springframework.org/tags/form" %>
<%@ taglib prefix="validator" uri="http://www.springmodules.org/tags/commons-validator" %>
<c:set var="pageTitle"><spring:message code="comUssUmt.userManagePasswordUpdt.title"/></c:set>
<!DOCTYPE html>
<html>
<head>
<title>${pageTitle} <spring:message code="title.create" /></title><!-- 기업회원 비밀번호변경 -->
<meta http-equiv="content-type" content="text/html; charset=utf-8">
<link type="text/css" rel="stylesheet" href="<c:url value='/css/egovframework/com/com.css' />">
<script type="text/javascript" src="<c:url value="/validator.do"/>"></script>
<validator:javascript formName="entrprsPasswordManageVO" staticJavascript="false" xhtml="true" cdata="false"/>
<script type="text/javaScript" language="javascript" defer="defer">

function fnListPage(){
    document.entrprsManageVO.action = "<c:url value='/uss/umt/EgovEntrprsManage.do'/>";
    document.entrprsManageVO.submit();
}
function fnUpdate(form){
    if(validateEntrprsPasswordManageVO(form)){
    	if(form.password.value != form.password2.value){
            alert("<spring:message code="fail.user.passwordUpdate2" />");
            return;
        }
    	form.submit();
    }
}
function fnUmtPasswordCancel(formId) {
    var f = document.getElementById(formId);
    if (!f) {
        return;
    }
    var names = ['oldPassword', 'password', 'password2'];
    for (var i = 0; i < names.length; i++) {
        var el = f.elements[names[i]];
        if (el) {
            el.value = '';
        }
    }
}
<c:if test="${!empty resultMsg}">alert("<spring:message code="${resultMsg}" />");</c:if>
</script>
</head>
<body>
        <!-- content start -->
        <form:form id="umtEntrprsPasswordForm" modelAttribute="entrprsPasswordManageVO" method="post" autocomplete="off" action="${pageContext.request.contextPath}/uss/umt/EgovEntrprsPasswordUpdt.do" onsubmit="fnUpdate(document.forms[0]); return false;">
              <!-- onsubmit="javascript:return FormValidation(document.entrprsManageVO);" >  -->
        <!-- 상세정보 사용자 삭제시 prameter 전달용 input -->
        <input name="checkedIdForDel" type="hidden" />
        <!-- 검색조건 유지 -->
        <input type="hidden" name="searchCondition" value="<c:out value='${userSearchVO.searchCondition}'/>"/>
        <input type="hidden" name="searchKeyword" value="<c:out value='${userSearchVO.searchKeyword}'/>"/>
        <input type="hidden" name="sbscrbSttus" value="<c:out value='${userSearchVO.sbscrbSttus}'/>"/>
        <input type="hidden" name="pageIndex" value="<c:out value='${userSearchVO.pageIndex}'/>"/>
        <!-- 우편번호검색 -->
        <input type="hidden" name="url" value="<c:url value='/sym/ccm/zip/EgovCcmZipSearchPopup.do'/>" />
        
 <div class="wTableFrm">
 	<!-- 타이틀 -->
	<h2><spring:message code="comUssUmt.entrprsUserManage.title" /> ${pageTitle}</h2>
	
	<!-- 등록폼 -->
	<table class="wTable" summary="<spring:message code="common.summary.list" arguments="${pageTitle}" />">
	<caption>${pageTitle} <spring:message code="title.create" /></caption>
	<colgroup>
		<col style="width: 16%;"><col style="width: ;">
	</colgroup>
	<tbody>
		<!-- 입력 -->
		<c:set var="inputTxt"><spring:message code="input.input" /></c:set>
		<!-- 일반회원아이디 -->
		<c:set var="title"><spring:message code="comUssUmt.entrprsUserManageRegist.id" /></c:set>
		<tr>
			<th>${title}</th>
			<td class="left">
                    <%-- KISA 보안취약점 조치(KVE-2026-3789) - 아이디는 수정할 수 없으므로 입력란 대신 텍스트로 표시한다 --%><c:out value='${entrprsPasswordManageVO.entrprsmberId}'/><input type="hidden" name="entrprsmberId" id="entrprsmberId" value="<c:out value='${entrprsPasswordManageVO.entrprsmberId}'/>"/>
                    <input name="uniqId" id="uniqId" type="hidden" size="20" value="<c:out value='${entrprsPasswordManageVO.uniqId}'/>">
                    <input name="userTy" id="userTy" type="hidden" size="20" value="<c:out value='${entrprsPasswordManageVO.userTy}'/>">
			</td>
		</tr>
		
		<!-- 기존 비밀번호 -->
		<c:set var="title"><spring:message code="comUssUmt.userManagePasswordUpdt.oldPass" /></c:set>
		<tr>
			<th>${title}<span class="pilsu">*</span></th>
			<td class="left">
				<form:input path="oldPassword" id="oldPassword" type="password" autocomplete="off" size="20" maxlength="100" style="width:70%"/>
				<div><form:errors path="oldPassword" cssClass="error" /></div>
			</td>
		</tr>
		<!-- 비밀번호 -->
		<c:set var="title"><spring:message code="comUssUmt.userManagePasswordUpdt.pass" /></c:set>
		<tr>
			<th>${title}<span class="pilsu">*</span></th>
			<td class="left">
				<div>
					<form:input path="password" id="password" type="password" autocomplete="new-password" size="20" maxlength="100" style="width:70%"/>
				    <div><form:errors path="password" cssClass="error" /></div>
				</div>
				<div>
					<div><spring:message code="info.password.rule.password1" /></div> 
					<div><spring:message code="info.password.rule.pwdcheckcomb3" /></div> 
					<div><spring:message code="info.password.rule.pwdcheckseries" /></div> 
				</div>
			</td>
		</tr>
		<!-- 비밀번호확인 -->
		<c:set var="title"><spring:message code="comUssUmt.userManagePasswordUpdt.passConfirm" /></c:set>
		<tr>
			<th>${title}<span class="pilsu">*</span></th>
			<td class="left">
				<form:input path="password2" id="password2" type="password" autocomplete="new-password" size="20" maxlength="100" style="width:70%"/>
			    <div><form:errors path="password2" cssClass="error" /></div>
			</td>
		</tr>
	</tbody>
	</table>
		</form:form>

	<!-- 하단 버튼 -->
	<div class="btn">
	<input type="submit" class="s_submit" value="<spring:message code="button.update" />" title="<spring:message code="button.update" /> <spring:message code="input.button" />" />

	<span class="btn_s"><a href="<c:url value='/uss/umt/EgovEntrprsManage.do' />"  title="<spring:message code="button.list" /> <spring:message code="input.button" />"><spring:message code="button.list" /></a></span>
	<button type="button" class="btn_s2" onClick="fnUmtPasswordCancel('umtEntrprsPasswordForm'); return false;" title="<spring:message code="button.reset" /> <spring:message code="input.button" />"><spring:message code="button.reset" /></button>
	</div><div style="clear:both;"></div>
	
</div>
</body>
</html>
