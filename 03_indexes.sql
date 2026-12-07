/* =====================================================================
   03_indexes.sql  -  indexing for the real query workload
   WORKFLOW (this is what the mentor wants to see):
     1. Run 02_seed_data.sql
     2. Run the "BASELINE" block of 05_analytics_and_edge_cases.sql with
        Actual Execution Plan ON (Ctrl+M) and SET STATISTICS IO, TIME ON
        -> note logical reads / elapsed time / scans
     3. Run THIS script
     4. Re-run the same block -> compare (scans -> seeks, reads drop)

   Already free from constraints in 01 (don't duplicate them):
     Enrollments(StudentId, SectionId)      Attendance(EnrollmentId, SessionDate)
     AssessmentScores(EnrollmentId, Component)   ClassSections(CourseId, TermId, SectionCode)
     FeeAccounts(StudentId, TermId)
   ===================================================================== */
USE UniversityOpsDB;
GO

-- Section roster / seat counting: WHERE SectionId = ? AND Status <> 'Dropped'
CREATE INDEX IX_Enrollments_Section
    ON dbo.Enrollments (SectionId) INCLUDE (StudentId, Status, GradePoint, FinalScore);

-- Student transcript / GPA: filter on student + status, read grade columns without key lookups
CREATE INDEX IX_Enrollments_Student_Status
    ON dbo.Enrollments (StudentId, Status) INCLUDE (SectionId, GradePoint, FinalScore, LetterGrade);

-- Attendance %: unique index on (EnrollmentId, SessionDate) has no Status, so every row would need a
-- key lookup. This covering index turns the attendance aggregate into a pure index scan/seek.
CREATE INDEX IX_Attendance_Enrollment_Covering
    ON dbo.AttendanceRecords (EnrollmentId) INCLUDE (SessionDate, Status);

-- Date-range reports ("attendance last month"): range seek on SessionDate
CREATE INDEX IX_Attendance_SessionDate
    ON dbo.AttendanceRecords (SessionDate) INCLUDE (EnrollmentId, Status);

-- Timetable by term (clash detection, seat views)
CREATE INDEX IX_Sections_Term
    ON dbo.ClassSections (TermId) INCLUDE (CourseId, FacultyId, SectionCode, Capacity, RoomCode, DayOfWeek, StartTime, EndTime);

-- Foreign keys that no constraint index already leads with
CREATE INDEX IX_Students_Program    ON dbo.Students (ProgramId) INCLUDE (RollNo, FullName, Status);
CREATE INDEX IX_Courses_Department  ON dbo.Courses  (DepartmentId);
CREATE INDEX IX_Faculty_Department  ON dbo.Faculty  (DepartmentId);
CREATE INDEX IX_Sections_Faculty    ON dbo.ClassSections (FacultyId);
CREATE INDEX IX_Prereq_Prereq       ON dbo.CoursePrerequisites (PrereqCourseId);

-- Fee holds: look up "anyone owing money" quickly
CREATE INDEX IX_Fee_Student_Outstanding
    ON dbo.FeeAccounts (StudentId) INCLUDE (TermId, Outstanding);

-- Refresh statistics so the optimiser sees the new data volumes
UPDATE STATISTICS dbo.Enrollments;
UPDATE STATISTICS dbo.AttendanceRecords;
UPDATE STATISTICS dbo.ClassSections;
GO

SELECT OBJECT_NAME(i.object_id) AS TableName, i.name AS IndexName, i.type_desc,
       CAST(SUM(ps.used_page_count) * 8 / 1024.0 AS DECIMAL(10,2)) AS SizeMB
FROM sys.indexes i
JOIN sys.dm_db_partition_stats ps ON ps.object_id = i.object_id AND ps.index_id = i.index_id
WHERE OBJECTPROPERTY(i.object_id, 'IsUserTable') = 1
GROUP BY i.object_id, i.name, i.type_desc
ORDER BY TableName, IndexName;
