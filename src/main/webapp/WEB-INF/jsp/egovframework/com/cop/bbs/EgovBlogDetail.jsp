<%
 /**
  * @Class Name : EgovBlogDetail.jsp
  * @Description : EgovBlogDetail 화면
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
<%pageContext.setAttribute("crlf", "\r\n"); %>
<c:set var="pageTitle"><spring:message code="comCopBlog.blogMasterVO.title"/></c:set>
<!DOCTYPE html>
<html>
<head>
<title>${pageTitle} <spring:message code="title.detail" /></title><!-- 블로그 상세조회 -->
<meta http-equiv="content-type" content="text/html; charset=utf-8">
<link type="text/css" rel="stylesheet" href="<c:url value='/css/egovframework/com/com.css' />">
<script type="text/javascript">
/* ********************************************************
 * 블로그로 이동
 ******************************************************** */
function fn_egov_selectArticleBlogList() {
	document.BlogMasterForm.action = "<c:url value='/cop/bbs/selectArticleBlogList.do'/>";
	document.BlogMasterForm.submit();
}
</script>
</head>
<body>
<!-- javascript warning tag  -->
<noscript class="noScriptTitle"><spring:message code="common.noScriptTitle.msg" /></noscript>

<form name="BlogMasterForm" action="${pageContext.request.contextPath}/cop/bbs/updateBlogMasterView.do" method="post">
<c:if test="${not empty _csrf}"><input type="hidden" name="${_csrf.parameterName}" value="${_csrf.token}"/></c:if>
<div class="wTableFrm">
	<!-- 타이틀 -->
	<h2>${pageTitle} <spring:message code="title.detail" /></h2><!-- 블로그 상세조회 -->

	<!-- 상세조회 -->
	<table class="wTable" summary="<spring:message code="common.summary.inqire" arguments="${pageTitle}" />">
	<caption>${pageTitle} <spring:message code="title.detail" /></caption>
	<colgroup>
		<col style="width: ;">
		<col style="width: ;">
		<col style="width: ;">
		<col style="width: ;">
		<col style="width: ;">
		<col style="width: ;">
	</colgroup>
	<tbody>
		<!-- 블로그명 -->
		<tr>
			<th><spring:message code="comCopBlog.blogMasterVO.detail.blogNm" /></th>
			<td colspan="5" class="left"><c:out value="${result.blogNm}"/></td>
		</tr>
		<!-- 등록자, 등록일, 사용여부 -->
		<tr>
			<th><spring:message code="table.reger" /></th>
			<td class="left"><c:out value="${result.frstRegisterNm}"/></td>
			<th><spring:message code="table.regdate" /></th>
			<td class="left"><c:out value="${result.frstRegisterPnttm}"/></td>
			<th><spring:message code="comCopBlog.blogMasterVO.detail.useAt" /></th>
			<td class="left"><c:out value="${result.useAt}"/><c:if test="${closedByAdmin}"> <spring:message code="comCopBlog.blogMasterVO.list.closedByAdmin" /></c:if></td>
		</tr>
		<!-- 블로그 소개내용 -->
		<tr>
			<th class="vtop"><spring:message code="comCopBlog.blogMasterVO.detail.blogIntrcn" /></th>
			<td colspan="5" class="cnt">
				<span style="white-space:pre-line"><c:out value="${result.blogIntrcn}"/></span>
			</td>
		</tr>
		
		<c:if test="${result.useAt == 'Y' }">
		<!-- 블로그 주소 -->
		<tr>
			<th class="vtop"><spring:message code="comCopBlog.blogMasterVO.detail.blogAdres" /></th>
			<td colspan="5" class="cnt">
			<a href="javascript:void(0);" onclick="fn_egov_selectArticleBlogList(); return false;">/cop/bbs/selectArticleBlogList.do</a>
			</td>
		</tr>
		</c:if>
		
	</tbody>
	</table>
	<!-- 하단 버튼 -->
	<div class="btn">
		<%-- 개설자(관리자가 중지한 블로그 제외)와 관리자에게만 보여 준다 --%>
		<c:if test="${canEdit}"><input type="submit" class="s_submit" value="<spring:message code="button.update" />" title="<spring:message code="title.update" /> <spring:message code="input.button" />" /></c:if><!-- 수정 -->
		<span class="btn_s"><a href="<c:url value='/cop/bbs/selectBlogList.do' />"  title="<spring:message code="title.list" /> <spring:message code="input.button" />"><spring:message code="button.list" /></a></span><!-- 목록 -->
	</div><div style="clear:both;"></div>
	
</div>

<input name="blogId" type="hidden" value="<c:out value="${result.blogId}" />">
<input name="bbsId" type="hidden" value="<c:out value="${result.bbsId}" />">
</form>

</body>
</html>
