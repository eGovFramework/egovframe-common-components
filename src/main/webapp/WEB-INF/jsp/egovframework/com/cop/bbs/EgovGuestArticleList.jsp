<%
 /**
  * @Class Name : EgovGuestArticleList.jsp
  * @Description : EgovGuestArticleList 화면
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
<%@ taglib prefix="ui" uri="http://egovframework.gov/ctl/ui" %>
<%@ taglib prefix="spring" uri="http://www.springframework.org/tags"%>
<%@ taglib prefix="form" uri="http://www.springframework.org/tags/form" %>
<%@ taglib prefix="validator" uri="http://www.springmodules.org/tags/commons-validator" %>
<%pageContext.setAttribute("crlf", "\r\n"); %>
<c:set var="pageTitle"><spring:message code="comCopBbs.articleVO.guest.title"/></c:set>
<c:set var="guestPasswordDelete"><spring:message code="comCopBbs.articleVO.guest.password.delete"/></c:set>
<!DOCTYPE html>
<html>
<head>
<title>${pageTitle} <spring:message code="title.detail" /></title>
<meta http-equiv="content-type" content="text/html; charset=utf-8">
<link type="text/css" rel="stylesheet" href="<c:url value='/css/egovframework/com/com.css' />">
<script type="text/javascript">
/* ********************************************************
 * 삭제처리
 ******************************************************** */
 function fn_egov_delete_guest(nttId){
	if(confirm("<spring:message code="common.delete.msg" />")){	
		// Delete하기 위한 키값을 셋팅
		document.articleForm.nttId.value = nttId;	
		document.articleForm.password.value = document.getElementById("guestPassword" + nttId).value;
		document.articleForm.action = "<c:url value='/cop/bbs/deleteGuestArticle.do'/>";
		document.articleForm.submit();	
	}	
}	
 /* ********************************************************
  * 등록처리
  ******************************************************** */
 function fn_egov_insert_guest(form) {
		if (!validateArticleVO(form)){
			return;
		}
		if (confirm('<spring:message code="common.regist.msg" />')) {
			form.submit();
		}
	}
 /* ********************************************************
  * 수정처리
  ******************************************************** */
	function fn_egov_updt_guest(form) {
		if (!validateArticleVO(form)){
			return;
		}

		if (confirm('<spring:message code="common.update.msg" />')) {

			form.action = "<c:url value='/cop/bbs/updateGuestArticle.do'/>";
			form.submit();
		}
	}
/* ********************************************************
 * 비밀번호 재설정
 ******************************************************** */
	function fn_egov_reset_guest_password(form) {
		if (form.accountPassword.value === '' || form.newPassword.value === '') {
			alert('<spring:message code="comCopBbs.articleVO.guest.password.reset.required" />');
			return false;
		}
		// 고치던 내용을 함께 보내 재설정 뒤에도 남긴다
		form.nttCn.value = document.forms[1].nttCn.value;
		return true;
	}
/* ********************************************************
 * 수정전 처리
 ******************************************************** */
	function fn_egov_selectGuestForupdt(nttId) {
		document.articleForm.nttId.value = nttId;	
		document.articleForm.action = "<c:url value='/cop/bbs/updateGuestArticleView.do'/>";
		document.articleForm.submit();
	}
	

/* ********************************************************
 * 페이징 처리
 ******************************************************** */
function fn_egov_select_guestList(pageNo) {
	document.articleForm.pageIndex.value = pageNo;
	document.articleForm.nttId.value = 0;
	document.articleForm.action = "<c:url value='/cop/bbs/selectGuestArticleList.do'/>";
	document.articleForm.submit();
}
</script>
<!-- 댓글 작성 스크립트  -->
<script type="text/javascript" src="<c:url value="/validator.do"/>"></script>
<validator:javascript formName="articleVO" staticJavascript="false" xhtml="true" cdata="false"/>
</head>
<body>
<!-- javascript warning tag  -->
<noscript class="noScriptTitle"><spring:message code="common.noScriptTitle.msg" /></noscript>

<!-- 방명록 리스트 출력 -->
<form:form name="articleForm" modelAttribute="searchVO" action="${pageContext.request.contextPath}/cop/bbs/updateGuestArticleView.do" method="post">
<div class="board">
<h2>${pageTitle}</h2>
<div class="reply">
	<ul>
		<c:forEach var="result" items="${resultList}" varStatus="status">
		<li>
			<div class="top">
				<strong><c:out value="${result.frstRegisterNm}" /></strong>
				<span class="bar">|</span>
				<span class="date"><c:out value="${result.frstRegisterPnttm}" /></span>
			</div>
			<p class="txt">
				<span style="white-space:pre-line"><c:out value="${result.nttCn}"/></span>
			</p>
			<div class="bottom">
				<c:if test="${result.frstRegisterId == sessionUniqId}">
				<%-- name 이 없어 전송되지 않는다. 삭제할 때 해당 글의 값만 hidden 으로 옮긴다 --%>
				<input type="password" id="guestPassword<c:out value="${result.nttId}"/>" size="24" maxlength="20" autocomplete="new-password" title="${guestPasswordDelete}" placeholder="${guestPasswordDelete}"
					onkeydown="if(event.key === 'Enter'){event.preventDefault(); fn_egov_delete_guest(<c:out value="${result.nttId}"/>);}">
				<span class="btn_s"><a href="javascript:fn_egov_selectGuestForupdt(<c:out value="${result.nttId}"/>)"  title="<spring:message code="button.update" /> <spring:message code="input.button" />"><spring:message code="button.update" /> </a></span>&nbsp;
				<span class="btn_s"><a href="javascript:fn_egov_delete_guest(<c:out value="${result.nttId}"/>)"  title="<spring:message code="button.delete" /> <spring:message code="input.button" />"><spring:message code="button.delete" /></a></span>
				</c:if>
			</div>
		</li>
		</c:forEach>
		<c:if test="${fn:length(resultList) == 0}">
		<li>
	  		<p class="txt"><spring:message code="common.noguest.msg" /></p>
  		</li>
		 </c:if>
	</ul>
</div>

<!-- 방명록 페이징 -->
<div class="paging">
		<ul>
		<ui:pagination paginationInfo="${paginationInfo}" type="image" jsFunction="fn_egov_select_guestList"/>
		</ul>
</div>

</div>

<input name="pageIndex" type="hidden" value="<c:out value='${articleVO.pageIndex}'/>">
<input name="nttId" type="hidden" value="">
<input name="password" type="hidden" value="">
<input name="bbsId" type="hidden" value="<c:out value='${boardMasterVO.bbsId}'/>">
</form:form>

<!-- 방명록 입력폼 -->
<form:form modelAttribute="articleVO" action="${pageContext.request.contextPath}/cop/bbs/insertGuestArticle.do" method="post" onSubmit="${articleVO.nttId == '0' ? 'fn_egov_insert_guest' : 'fn_egov_updt_guest'}(document.forms[1]); return false; " style="float:left; clear:both;">
	<div class="wTableFrm" >
	<table class="board_list top_line">
		<caption>${pageTitle } <spring:message code="title.create" /></caption>
		<colgroup>
			<col style="width: 16%;"><col style="width: ;">
		</colgroup>
		<tbody>
			<!-- 비밀번호: 새 글은 선택 입력, 수정은 비밀번호가 있는 글만 확인 -->
			<c:if test="${articleVO.nttId == '0' or not empty articleVO.password}">
			<tr>
				<th><label for="guestPassword"><spring:message code="comCopBbs.articleVO.guest.password"/><c:if test="${articleVO.nttId != '0'}"> <span class="pilsu">*</span></c:if></label></th>
				<td class="left">
					<input type="password" id="guestPassword" name="password" size="20" maxlength="20" autocomplete="new-password">
					<c:choose>
						<c:when test="${articleVO.nttId == '0'}"><spring:message code="comCopBbs.articleVO.guest.password.regist"/></c:when>
						<c:otherwise><spring:message code="comCopBbs.articleVO.guest.password.confirm"/></c:otherwise>
					</c:choose>
				</td>
			</tr>
			</c:if>
			<!-- 방명록 내용  -->
			<c:set var="title"><spring:message code="comCopBbs.articleVO.regist.nttCn"/> </c:set>
			<tr>
				<th><label for="nttCn">${title } <span class="pilsu">*</span></label></th>
				<td class="nopd">
					<form:textarea path="nttCn" title="${title} ${inputTxt}" cols="300" rows="20" cssClass="re_txt"/>   
					<div><form:errors path="nttCn" cssClass="error" /></div>
					<c:choose>
						<c:when test="${articleVO.nttId == '0'}">
							<span style="float:left;"><a href="javascript:fn_egov_insert_guest(document.forms[1]); " class="btn_s re_btn" title="<spring:message code="button.comment" /> <spring:message code="input.button" />"><spring:message code="button.comment" /><spring:message code="button.create" /></a></span>
						</c:when>
						<c:otherwise>
							<span style="float:left;"><a href="javascript:fn_egov_updt_guest(document.forms[1]); " class="btn_s re_btn"title="<spring:message code="button.update" /> <spring:message code="input.button" />"><spring:message code="button.comment" /><spring:message code="button.update" /></a></span>
						</c:otherwise>
					</c:choose>
				</td>
			</tr>
		</tbody>
	</table>
	</div>

<input name="nttId" type="hidden" value="<c:out value='${articleVO.nttId}'/>">
<input name="bbsId" type="hidden" value="<c:out value='${boardMasterVO.bbsId}'/>">
<!-- validator 검증용 -->
<input name="nttSj" type="hidden" value="guestbook"/>
</form:form>


<%-- 비밀번호를 넣어 쓴 글을 수정할 때만: 로그인 비밀번호로 본인 확인 후 비밀번호 재설정 --%>
<c:if test="${articleVO.nttId != '0' and not empty articleVO.password}">
<form:form modelAttribute="articleVO" id="guestPasswordResetForm" name="guestPasswordResetForm" action="${pageContext.request.contextPath}/cop/bbs/resetGuestArticlePassword.do" method="post" onsubmit="return fn_egov_reset_guest_password(this);" style="float:left; clear:both;">
	<div class="wTableFrm">
	<table class="board_list top_line">
		<caption><spring:message code="comCopBbs.articleVO.guest.password.reset"/></caption>
		<colgroup>
			<col style="width: 16%;"><col style="width: ;">
		</colgroup>
		<tbody>
			<tr>
				<th><spring:message code="comCopBbs.articleVO.guest.password.reset"/></th>
				<td class="left">
					<p><spring:message code="comCopBbs.articleVO.guest.password.reset.guide"/></p>
					<label for="accountPassword"><spring:message code="comCopBbs.articleVO.guest.password.reset.account"/></label>
					<input type="password" id="accountPassword" name="accountPassword" size="16" autocomplete="current-password">
					<label for="newPassword"><spring:message code="comCopBbs.articleVO.guest.password.reset.new"/></label>
					<input type="password" id="newPassword" name="newPassword" size="16" maxlength="20" autocomplete="new-password">
					<input type="submit" class="btn_s" value="<spring:message code="comCopBbs.articleVO.guest.password.reset"/>">
				</td>
			</tr>
		</tbody>
	</table>
	</div>
<input name="nttId" type="hidden" value="<c:out value='${articleVO.nttId}'/>">
<input name="bbsId" type="hidden" value="<c:out value='${boardMasterVO.bbsId}'/>">
<input name="nttCn" type="hidden" value="">
</form:form>
</c:if>

<%-- 수정·삭제가 거부된 이유(비밀번호 불일치)나 비밀번호 재설정 결과를 알려 준다 --%>
<c:if test="${not empty msg}">
<script type="text/javascript">
	alert("<c:out value='${msg}'/>");
</script>
</c:if>
</body>
</html>
