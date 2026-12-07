/* =====================================================================
   05_analytics_and_edge_cases.sql
   Part A : BASELINE performance block (run before AND after 03_indexes.sql)
   Part B : analytical queries (CTEs + window functions)
   Part C : edge-case demos for the stored procedures
   Part D : data-quality / integrity checks
   In SSMS press Ctrl+M (Actual Execution Plan) before running Part A.
   ===================================================================== */
USE UniversityOpsDB;
GO

/* =====================================================================
   PART A - BASELINE  (before/after index comparison)
   Record for each query: logical reads, CPU/elapsed ms, scan vs seek.
   Optional on a TEST box only, to get cold-cache numbers:
        CHECKPOINT; DBCC DROPCLEANBUFFERS;
   ===================================================================== */
SET STATISTICS IO, TIME ON;

-- A1. NON-SARGable: function on the column forces a scan, index on SessionDate is useless
SELECT COUNT(*) AS Sessions
FROM dbo.AttendanceRecords
WHERE YEAR(SessionDate) = 2026 AND MONTH(SessionDate) = 10;

-- A2. SARGable rewrite of the same question: half-open range -> Index Seek on IX_Attendance_SessionDate
SELECT COUNT(*) AS Sessions
FROM dbo.AttendanceRecords
WHERE SessionDate >= '2026-10-01' AND SessionDate < '2026-11-01';

-- A3. Attendance-risk report for the current term (join + aggregate over ~100k attendance rows)
SELECT TOP (20) * FROM dbo.fn_GetAtRiskAttendance(6, 70) ORDER BY AttendancePct, RollNo;

-- A4. Whole-university student summary (CGPA + attendance + standing)
SELECT COUNT(*) AS Students, AVG(CGPA) AS AvgCGPA, AVG(AttendancePct) AS AvgAttendance
FROM dbo.vw_StudentAcademicSummary;

-- A5. Seat availability for the current term
SELECT TOP (20) * FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 ORDER BY SeatsLeft;

SET STATISTICS IO, TIME OFF;
GO

/* =====================================================================
   PART B - ANALYTICS
   ===================================================================== */

-- B1. Top 5 students per program by CGPA (DENSE_RANK keeps ties together)
;WITH ranked AS (
    SELECT ProgramName, RollNo, FullName, CGPA, EarnedCredits,
           DENSE_RANK() OVER (PARTITION BY ProgramId ORDER BY CGPA DESC) AS ProgramRank
    FROM dbo.vw_StudentAcademicSummary
    WHERE CGPA IS NOT NULL
)
SELECT * FROM ranked WHERE ProgramRank <= 5 ORDER BY ProgramName, ProgramRank, RollNo;

-- B2. Term-over-term GPA change (LAG) + cumulative earned credits (running SUM)
SELECT t.StudentId, t.TermId, t.TermGPA,
       LAG(t.TermGPA) OVER (PARTITION BY t.StudentId ORDER BY t.TermId)                 AS PrevTermGPA,
       t.TermGPA - LAG(t.TermGPA) OVER (PARTITION BY t.StudentId ORDER BY t.TermId)     AS GPAChange,
       SUM(t.EarnedCredits) OVER (PARTITION BY t.StudentId ORDER BY t.TermId
                                  ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)     AS CumulativeCredits
FROM dbo.vw_StudentTermGPA t
WHERE t.StudentId BETWEEN 1 AND 5
ORDER BY t.StudentId, t.TermId;

-- B3. Worst 3 attendance cases in each course this term (CTE + ROW_NUMBER filter)
;WITH risk AS (
    SELECT r.*, ROW_NUMBER() OVER (PARTITION BY r.CourseCode ORDER BY r.AttendancePct, r.RollNo) AS rn
    FROM dbo.fn_GetAtRiskAttendance(6, 70) r
)
SELECT CourseCode, SectionCode, RollNo, FullName, AttendancePct
FROM risk WHERE rn <= 3 ORDER BY CourseCode, rn;

-- B4. Students on Probation / Warning with attendance also under 70% (double risk)
SELECT TOP (25) RollNo, FullName, ProgramName, CGPA, AttendancePct, Standing
FROM dbo.vw_StudentAcademicSummary
WHERE Standing IN ('Probation','Academic Warning') AND AttendancePct < 70
ORDER BY CGPA, AttendancePct;

-- B5. Grade distribution per course, Spring 2026 (conditional aggregation = one pass, no PIVOT needed)
SELECT c.CourseCode,
       COUNT(*)                                                   AS Students,
       SUM(CASE WHEN e.LetterGrade IN ('O','A+') THEN 1 ELSE 0 END) AS Distinction,
       SUM(CASE WHEN e.LetterGrade IN ('A','B+') THEN 1 ELSE 0 END) AS FirstClass,
       SUM(CASE WHEN e.LetterGrade IN ('B','C')  THEN 1 ELSE 0 END) AS Pass,
       SUM(CASE WHEN e.LetterGrade = 'F'         THEN 1 ELSE 0 END) AS Fail,
       CAST(AVG(e.FinalScore) AS DECIMAL(5,2))                    AS AvgScore
FROM dbo.Enrollments e
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId AND cs.TermId = 5
JOIN dbo.Courses c        ON c.CourseId   = cs.CourseId
WHERE e.Status IN ('Completed','Failed')
GROUP BY c.CourseCode
ORDER BY Fail DESC, c.CourseCode;

-- B6. Faculty pass-rate league (HAVING keeps only instructors with a meaningful sample)
SELECT f.EmployeeCode, f.FullName, d.DeptCode, COUNT(*) AS GradedEnrolments,
       CAST(100.0 * SUM(CASE WHEN e.Status = 'Completed' THEN 1 ELSE 0 END) / COUNT(*) AS DECIMAL(5,2)) AS PassPct,
       RANK() OVER (ORDER BY 1.0 * SUM(CASE WHEN e.Status = 'Completed' THEN 1 ELSE 0 END) / COUNT(*)) AS PassRateRank
FROM dbo.Faculty f
JOIN dbo.Departments d     ON d.DepartmentId = f.DepartmentId
JOIN dbo.ClassSections cs  ON cs.FacultyId = f.FacultyId
JOIN dbo.Enrollments e     ON e.SectionId = cs.SectionId AND e.Status IN ('Completed','Failed')
GROUP BY f.EmployeeCode, f.FullName, d.DeptCode
HAVING COUNT(*) >= 100
ORDER BY PassPct, f.EmployeeCode;

-- B7. Timetable clash detector (self-join on overlapping time windows) - expect 0 rows on seed data
SELECT a.TermId, a.SectionId AS SectionA, b.SectionId AS SectionB,
       a.FacultyId AS FacultyA, b.FacultyId AS FacultyB, a.RoomCode AS RoomA, b.RoomCode AS RoomB,
       a.DayOfWeek, a.StartTime AS StartA, a.EndTime AS EndA, b.StartTime AS StartB, b.EndTime AS EndB
FROM dbo.ClassSections a
JOIN dbo.ClassSections b
  ON  a.TermId = b.TermId AND a.DayOfWeek = b.DayOfWeek AND a.SectionId < b.SectionId
  AND a.StartTime < b.EndTime AND b.StartTime < a.EndTime
  AND (a.FacultyId = b.FacultyId OR a.RoomCode = b.RoomCode);

-- B8. Students blocked by a fee hold + how much they owe
SELECT TOP (20) s.RollNo, s.FullName, h.OutstandingPriorTerms
FROM dbo.vw_StudentFeeHold h
JOIN dbo.Students s ON s.StudentId = h.StudentId
ORDER BY h.OutstandingPriorTerms DESC, s.RollNo;

-- B9. One student's transcript via the inline TVF
SELECT * FROM dbo.fn_GetStudentTranscript(1) ORDER BY TermId, CourseCode;
GO

/* =====================================================================
   PART C - EDGE-CASE DEMOS (each failure is caught and shown, not fatal)
   ===================================================================== */
SET NOCOUNT ON;

-- C1. Happy path: re-activate a Dropped enrolment (writes an audit row through the trigger)
DECLARE @Stu INT, @Sec INT, @Enr BIGINT;
SELECT TOP (1) @Stu = e.StudentId, @Sec = e.SectionId
FROM dbo.Enrollments e JOIN dbo.Students s ON s.StudentId = e.StudentId
WHERE e.Status = 'Dropped' AND s.Status = 'Active'
ORDER BY e.StudentId;
EXEC dbo.usp_EnrollStudent @StudentId = @Stu, @SectionId = @Sec, @EnrollmentId = @Enr OUTPUT;
SELECT 'C1 enrolled OK' AS Demo, @Stu AS StudentId, @Sec AS SectionId, @Enr AS EnrollmentId;
SELECT * FROM dbo.EnrollmentAudit WHERE EnrollmentId = @Enr;
GO

-- C2. Prerequisite failure: a 2026 freshman (id 1801) tries a Level-2 course
DECLARE @Sec INT;
SELECT @Sec = SectionId FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 AND CourseCode = 'CSE203' AND SectionCode = 'A';
BEGIN TRY
    EXEC dbo.usp_EnrollStudent @StudentId = 1801, @SectionId = @Sec;
END TRY
BEGIN CATCH
    SELECT 'C2 prerequisite' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
GO

-- C3. Duplicate enrolment: student 1 re-enrols in a section he is already in
DECLARE @Sec INT;
SELECT TOP (1) @Sec = e.SectionId FROM dbo.Enrollments e
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
WHERE e.StudentId = 1 AND cs.TermId = 6 AND e.Status = 'Enrolled';
BEGIN TRY
    EXEC dbo.usp_EnrollStudent @StudentId = 1, @SectionId = @Sec;
END TRY
BEGIN CATCH
    SELECT 'C3 duplicate' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
GO

-- C4. Section full: shrink one section's capacity to its current headcount, try to enrol someone new, restore
DECLARE @Sec INT, @OldCap SMALLINT, @Seated INT, @Stu INT, @CourseId INT;
SELECT TOP (1) @Sec = SectionId, @OldCap = Capacity, @Seated = Seated
FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 AND Seated > 0 ORDER BY SectionId;
SELECT @CourseId = CourseId FROM dbo.ClassSections WHERE SectionId = @Sec;
SELECT TOP (1) @Stu = s.StudentId FROM dbo.Students s
WHERE s.Status = 'Active'
  AND NOT EXISTS (SELECT 1 FROM dbo.Enrollments e JOIN dbo.ClassSections c2 ON c2.SectionId = e.SectionId
                  WHERE e.StudentId = s.StudentId AND c2.CourseId = @CourseId)
ORDER BY s.StudentId;
UPDATE dbo.ClassSections SET Capacity = @Seated WHERE SectionId = @Sec;
BEGIN TRY
    EXEC dbo.usp_EnrollStudent @StudentId = @Stu, @SectionId = @Sec;
END TRY
BEGIN CATCH
    SELECT 'C4 section full' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
UPDATE dbo.ClassSections SET Capacity = @OldCap WHERE SectionId = @Sec;   -- restore
GO

-- C5. Credit cap: same student, tiny cap (8) so any third course trips it
DECLARE @Sec INT;
SELECT TOP (1) @Sec = SectionId FROM dbo.vw_SectionSeatAvailability
WHERE TermId = 6 AND CourseCode = 'CSE304' AND SeatsLeft > 0;
BEGIN TRY
    EXEC dbo.usp_EnrollStudent @StudentId = 1, @SectionId = @Sec, @MaxCredits = 8;
END TRY
BEGIN CATCH
    SELECT 'C5 credit cap / other rule' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
GO

-- C6. Timetable: partial-overlap section for a busy instructor is refused
DECLARE @F INT, @D TINYINT, @S TIME(0), @E TIME(0), @C INT;
SELECT TOP (1) @F = FacultyId, @D = DayOfWeek, @S = StartTime FROM dbo.ClassSections WHERE TermId = 6 ORDER BY SectionId;
SELECT TOP (1) @C = CourseId FROM dbo.ClassSections WHERE TermId = 6 ORDER BY SectionId DESC;
SET @E = DATEADD(MINUTE, 60, @S);
BEGIN TRY
    EXEC dbo.usp_CreateSection @CourseId = @C, @TermId = 6, @FacultyId = @F, @SectionCode = 'Z',
         @Capacity = 40, @RoomCode = 'LH-999', @DayOfWeek = @D,
         @StartTime = @S, @EndTime = @E;
END TRY
BEGIN CATCH
    SELECT 'C6 faculty clash' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
GO

-- C7. Batch attendance via table-valued parameter (one round trip for a whole class)
DECLARE @Sec INT;
SELECT TOP (1) @Sec = SectionId FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 AND Seated > 5 ORDER BY SectionId;
DECLARE @rows dbo.AttendanceBatchType;
INSERT @rows (EnrollmentId, Status)
SELECT TOP (10) EnrollmentId, 'P' FROM dbo.Enrollments WHERE SectionId = @Sec AND Status = 'Enrolled' ORDER BY EnrollmentId;
EXEC dbo.usp_RecordAttendanceBatch @SectionId = @Sec, @SessionDate = '2026-12-01', @Rows = @rows;   -- 10 inserted
EXEC dbo.usp_RecordAttendanceBatch @SectionId = @Sec, @SessionDate = '2026-12-01', @Rows = @rows;   -- 0 inserted, 0 updated (idempotent)
GO

-- C8. Finalize grades: fails first (Project/Final marks missing), then succeeds after marks are entered
DECLARE @Sec INT;
SELECT TOP (1) @Sec = SectionId FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 AND Seated > 5 ORDER BY SectionId;
BEGIN TRY
    EXEC dbo.usp_FinalizeCourseGrades @SectionId = @Sec;
END TRY
BEGIN CATCH
    SELECT 'C8a missing components' AS Demo, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg;
END CATCH;

INSERT dbo.AssessmentScores (EnrollmentId, Component, MarksObtained, MaxMarks)
SELECT e.EnrollmentId, w.Component, ROUND(w.MaxMarks * 0.75, 2), w.MaxMarks
FROM dbo.Enrollments e CROSS JOIN dbo.GradeWeights w
WHERE e.SectionId = @Sec AND e.Status = 'Enrolled'
  AND NOT EXISTS (SELECT 1 FROM dbo.AssessmentScores a WHERE a.EnrollmentId = e.EnrollmentId AND a.Component = w.Component);

EXEC dbo.usp_FinalizeCourseGrades @SectionId = @Sec;
SELECT TOP (5) EnrollmentId, Status, FinalScore, LetterGrade, GradePoint FROM dbo.Enrollments WHERE SectionId = @Sec;
SELECT TOP (5) * FROM dbo.EnrollmentAudit ORDER BY AuditId DESC;    -- status changes were audited
GO

/* =====================================================================
   PART D - DATA QUALITY CHECKS (all BadRows must be 0)
   ===================================================================== */
SELECT 'Students with duplicate roll no' AS CheckName, COUNT(*) AS BadRows
FROM (SELECT RollNo FROM dbo.Students GROUP BY RollNo HAVING COUNT(*) > 1) x
UNION ALL
SELECT 'Attendance rows outside term dates', COUNT(*)
FROM dbo.AttendanceRecords a
JOIN dbo.Enrollments e ON e.EnrollmentId = a.EnrollmentId
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
JOIN dbo.Terms t ON t.TermId = cs.TermId
WHERE a.SessionDate < t.StartDate OR a.SessionDate > t.EndDate
UNION ALL
SELECT 'Finished enrolments without full grade', COUNT(*)
FROM dbo.Enrollments WHERE Status IN ('Completed','Failed')
  AND (FinalScore IS NULL OR GradePoint IS NULL OR LetterGrade IS NULL)
UNION ALL
SELECT 'Over-capacity sections', COUNT(*)
FROM (SELECT cs.SectionId FROM dbo.ClassSections cs
      JOIN dbo.Enrollments e ON e.SectionId = cs.SectionId AND e.Status <> 'Dropped'
      GROUP BY cs.SectionId, cs.Capacity HAVING COUNT(*) > cs.Capacity) x
UNION ALL
SELECT 'Grade weights not summing to 100', COUNT(*)
FROM (SELECT SUM(WeightPct) AS W FROM dbo.GradeWeights HAVING SUM(WeightPct) <> 100) x;
