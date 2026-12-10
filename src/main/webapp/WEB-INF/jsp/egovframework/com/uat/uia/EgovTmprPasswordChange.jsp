<%@ page language="java" contentType="text/html; charset=UTF-8" pageEncoding="UTF-8"%>
<%@ taglib prefix="c" uri="http://java.sun.com/jsp/jstl/core" %>
<%@ taglib prefix="spring" uri="http://www.springframework.org/tags"%>
<%@ taglib prefix="form" uri="http://www.springframework.org/tags/form" %>
<%
 /**
  * @Class Name : EgovTmprPasswordChange.jsp
  * @Description : 임시 비밀번호 변경 화면 (비밀번호 찾기로 받은 임시 비밀번호로 로그인한 사용자)
  * @Modification Information
  *
  * @수정일               수정자            수정내용
  *  ----------   --------   ---------------------------
  *  2026.12.10   개발팀           최초 생성 - KISA 보안취약점 조치(KVE-2026-3639)
  */
%>
<!DOCTYPE html>
<html lang="ko">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<title><spring:message code="comUatUia.tmprPassword.title"/></title>
<link href="<c:url value="/css/egovframework/com/com.css"/>" rel="stylesheet" type="text/css">
<link href="<c:url value="/css/egovframework/com/button.css"/>" rel="stylesheet" type="text/css">
<script type="text/javascript">
<c:if test="${!empty resultMsg}">alert("<spring:message code="${resultMsg}" />");</c:if>
</script>
</head>
<body>
<div class="wTableFrm" style="max-width:600px;margin:40px auto;">
	<h2><spring:message code="comUatUia.tmprPassword.title"/></h2>
	<p><spring:message code="comUatUia.tmprPassword.guide1"/></p>
	<p><spring:message code="comUatUia.tmprPassword.guide2"/></p>
	<form:form id="tmprPasswordChangeForm" modelAttribute="tmprPasswordChangeVO" method="post" autocomplete="off"
		action="${pageContext.request.contextPath}/uat/uia/tmprPasswordChange.do">
		<table class="wTable">
			<colgroup>
				<col style="width:35%" />
				<col style="" />
			</colgroup>
			<tr>
				<th>ID</th>
				<td class="left"><c:out value="${loginId}"/></td>
			</tr>
			<tr>
				<th><label for="oldPassword"><spring:message code="comUatUia.tmprPassword.oldPassword"/></label> <span class="pilsu">*</span></th>
				<td class="left">
					<form:password path="oldPassword" maxlength="20" autocomplete="off" />
					<div><form:errors path="oldPassword" cssClass="error" /></div>
				</td>
			</tr>
			<tr>
				<th><label for="password"><spring:message code="comUatUia.tmprPassword.newPassword"/></label> <span class="pilsu">*</span></th>
				<td class="left">
					<form:password path="password" maxlength="20" autocomplete="off" />
					<div><form:errors path="password" cssClass="error" /></div>
				</td>
			</tr>
			<tr>
				<th><label for="password2"><spring:message code="comUatUia.tmprPassword.newPassword2"/></label> <span class="pilsu">*</span></th>
				<td class="left">
					<form:password path="password2" maxlength="20" autocomplete="off" />
					<div><form:errors path="password2" cssClass="error" /></div>
				</td>
			</tr>
		</table>
		<div class="btn">
			<input type="submit" class="s_submit" value="<spring:message code="comUatUia.tmprPassword.submit"/>" title="<spring:message code="comUatUia.tmprPassword.submit"/>" />
		</div>
	</form:form>
	<form name="tmprPasswordLogoutForm" method="post" action="${pageContext.request.contextPath}/uat/uia/actionLogout.do" style="margin-top:10px;">
		<c:if test="${not empty _csrf}"><input type="hidden" name="${_csrf.parameterName}" value="${_csrf.token}"/></c:if>
		<input type="submit" class="btn_s" value="<spring:message code="comUatUia.tmprPassword.logout"/>" title="<spring:message code="comUatUia.tmprPassword.logout"/>" />
	</form>
</div>
</body>
</html>
