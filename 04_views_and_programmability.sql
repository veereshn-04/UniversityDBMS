/* =====================================================================
   04_views_and_programmability.sql
   Views, inline TVFs, table type, and transactional stored procedures.
   Design rules used throughout:
     * set-based only (no cursors, no scalar UDFs, no row-by-row loops)
     * inline TVFs (optimiser expands them like views, scalar UDFs it can't)
     * business rules enforced in ONE place; constraints back them up
     * procs: SET XACT_ABORT ON + BEGIN TRAN + TRY/CATCH + THROW
   ===================================================================== */
USE UniversityOpsDB;
GO

/* ------------------------- VIEWS ------------------------- */

-- seats left per section (dropped students free their seat)
CREATE OR ALTER VIEW dbo.vw_SectionSeatAvailability
AS
SELECT cs.SectionId, cs.TermId, c.CourseCode, c.Title, cs.SectionCode, cs.RoomCode,
       cs.DayOfWeek, cs.StartTime, cs.EndTime, cs.Capacity,
       ISNULL(x.Seated, 0)                AS Seated,
       cs.Capacity - ISNULL(x.Seated, 0)  AS SeatsLeft
FROM dbo.ClassSections cs
JOIN dbo.Courses c ON c.CourseId = cs.CourseId
LEFT JOIN (SELECT SectionId, COUNT(*) AS Seated
           FROM dbo.Enrollments WHERE Status <> 'Dropped'
           GROUP BY SectionId) x ON x.SectionId = cs.SectionId;
GO

-- best attempt per student per course (retakes: highest grade point wins)
CREATE OR ALTER VIEW dbo.vw_StudentCourseBest
AS
SELECT x.StudentId, x.CourseId, x.Credits, x.GradePoint
FROM (SELECT e.StudentId, cs.CourseId, c.Credits, e.GradePoint,
             ROW_NUMBER() OVER (PARTITION BY e.StudentId, cs.CourseId
                                ORDER BY e.GradePoint DESC, cs.TermId DESC) AS rn
      FROM dbo.Enrollments e
      JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
      JOIN dbo.Courses c        ON c.CourseId   = cs.CourseId
      WHERE e.Status IN ('Completed','Failed')) x
WHERE x.rn = 1;
GO

-- GPA per student per term (credit-weighted)
CREATE OR ALTER VIEW dbo.vw_StudentTermGPA
AS
SELECT e.StudentId, cs.TermId,
       SUM(c.Credits)                                              AS AttemptedCredits,
       SUM(CASE WHEN e.GradePoint > 0 THEN c.Credits ELSE 0 END)   AS EarnedCredits,
       CAST(SUM(e.GradePoint * c.Credits) * 1.0 / SUM(c.Credits) AS DECIMAL(4,2)) AS TermGPA
FROM dbo.Enrollments e
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
JOIN dbo.Courses c        ON c.CourseId   = cs.CourseId
WHERE e.Status IN ('Completed','Failed')
GROUP BY e.StudentId, cs.TermId;
GO

-- one row per student: CGPA, credits, attendance %, academic standing
CREATE OR ALTER VIEW dbo.vw_StudentAcademicSummary
AS
WITH g AS (
    SELECT StudentId,
           SUM(Credits)                                          AS AttemptedCredits,
           SUM(CASE WHEN GradePoint > 0 THEN Credits ELSE 0 END) AS EarnedCredits,
           CAST(SUM(GradePoint * Credits) * 1.0 / NULLIF(SUM(Credits), 0) AS DECIMAL(4,2)) AS CGPA
    FROM dbo.vw_StudentCourseBest
    GROUP BY StudentId
), a AS (
    SELECT e.StudentId,
           SUM(CASE WHEN ar.Status IN ('P','L')     THEN 1 ELSE 0 END) AS Attended,
           SUM(CASE WHEN ar.Status IN ('P','L','A') THEN 1 ELSE 0 END) AS Counted   -- Excused not counted
    FROM dbo.AttendanceRecords ar
    JOIN dbo.Enrollments e ON e.EnrollmentId = ar.EnrollmentId
    GROUP BY e.StudentId
)
SELECT s.StudentId, s.RollNo, s.FullName, s.ProgramId, p.ProgramName, s.Status AS StudentStatus,
       g.AttemptedCredits, g.EarnedCredits, g.CGPA,
       CAST(100.0 * a.Attended / NULLIF(a.Counted, 0) AS DECIMAL(5,2)) AS AttendancePct,
       CASE WHEN g.CGPA IS NULL THEN 'New' ELSE sr.Standing END AS Standing
FROM dbo.Students s
JOIN dbo.Programs p ON p.ProgramId = s.ProgramId
LEFT JOIN g ON g.StudentId = s.StudentId
LEFT JOIN a ON a.StudentId = s.StudentId
OUTER APPLY (SELECT TOP (1) r.Standing FROM dbo.StandingRules r
             WHERE g.CGPA >= r.MinCGPA ORDER BY r.MinCGPA DESC) sr;
GO

-- fee hold: unpaid balance from any term before the current one
CREATE OR ALTER VIEW dbo.vw_StudentFeeHold
AS
SELECT f.StudentId, SUM(f.Outstanding) AS OutstandingPriorTerms
FROM dbo.FeeAccounts f
JOIN dbo.Terms cur ON cur.IsCurrent = 1
WHERE f.TermId < cur.TermId AND f.Outstanding > 0
GROUP BY f.StudentId;
GO

/* ------------------- INLINE TABLE-VALUED FUNCTIONS ------------------- */

CREATE OR ALTER FUNCTION dbo.fn_GetStudentTranscript (@StudentId INT)
RETURNS TABLE
AS RETURN
(
    SELECT t.TermId, t.TermName, c.CourseCode, c.Title, c.Credits, cs.SectionCode,
           e.Status, e.FinalScore, e.LetterGrade, e.GradePoint
    FROM dbo.Enrollments e
    JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
    JOIN dbo.Courses c        ON c.CourseId   = cs.CourseId
    JOIN dbo.Terms t          ON t.TermId     = cs.TermId
    WHERE e.StudentId = @StudentId AND e.Status <> 'Dropped'
);
GO

CREATE OR ALTER FUNCTION dbo.fn_GetAtRiskAttendance (@TermId INT, @MinAttendancePct DECIMAL(5,2))
RETURNS TABLE
AS RETURN
(
    SELECT s.StudentId, s.RollNo, s.FullName, c.CourseCode, cs.SectionCode, e.EnrollmentId,
           x.Attended, x.Counted,
           CAST(100.0 * x.Attended / x.Counted AS DECIMAL(5,2)) AS AttendancePct
    FROM dbo.ClassSections cs
    JOIN dbo.Enrollments e ON e.SectionId = cs.SectionId AND e.Status <> 'Dropped'
    JOIN dbo.Students s    ON s.StudentId = e.StudentId
    JOIN dbo.Courses c     ON c.CourseId  = cs.CourseId
    CROSS APPLY (SELECT SUM(CASE WHEN a.Status IN ('P','L')     THEN 1 ELSE 0 END) AS Attended,
                        SUM(CASE WHEN a.Status IN ('P','L','A') THEN 1 ELSE 0 END) AS Counted
                 FROM dbo.AttendanceRecords a
                 WHERE a.EnrollmentId = e.EnrollmentId) x
    WHERE cs.TermId = @TermId
      AND x.Counted > 0
      AND 100.0 * x.Attended / x.Counted < @MinAttendancePct
);
GO

/* ------------------------- TABLE TYPE ------------------------- */
IF TYPE_ID(N'dbo.AttendanceBatchType') IS NULL
    CREATE TYPE dbo.AttendanceBatchType AS TABLE
    (
        EnrollmentId BIGINT  NOT NULL PRIMARY KEY,
        Status       CHAR(1) NOT NULL CHECK (Status IN ('P','A','E','L'))
    );
GO

/* ------------------------- PROCEDURES ------------------------- */

/* usp_EnrollStudent
   Rules checked (in order): section exists, student Active, term is current,
   no duplicate / already passed, seat free, credit cap, prerequisites passed,
   no fee hold, no timetable clash. Section row is locked (UPDLOCK,HOLDLOCK) so two
   concurrent enrolments can never both take the last seat.
   A previously Dropped row is re-activated (UNIQUE(StudentId,SectionId) would block a new insert). */
CREATE OR ALTER PROCEDURE dbo.usp_EnrollStudent
    @StudentId    INT,
    @SectionId    INT,
    @MaxCredits   INT = 15,
    @EnrollmentId BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @CourseId INT, @TermId INT, @Capacity INT, @Credits INT, @IsCurrent BIT,
                @Day TINYINT, @Start TIME(0), @End TIME(0),
                @Seated INT, @CurCredits INT,
                @ExistingId BIGINT, @ExistingStatus VARCHAR(10), @Msg NVARCHAR(400);

        SELECT @CourseId = cs.CourseId, @TermId = cs.TermId, @Capacity = cs.Capacity,
               @Credits = c.Credits, @IsCurrent = t.IsCurrent,
               @Day = cs.DayOfWeek, @Start = cs.StartTime, @End = cs.EndTime
        FROM dbo.ClassSections cs WITH (UPDLOCK, HOLDLOCK)      -- serialise seat check per section
        JOIN dbo.Courses c ON c.CourseId = cs.CourseId
        JOIN dbo.Terms   t ON t.TermId   = cs.TermId
        WHERE cs.SectionId = @SectionId;

        IF @CourseId IS NULL
            THROW 50001, 'Section not found.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Students WHERE StudentId = @StudentId AND Status = 'Active')
            THROW 50002, 'Student not found or not Active.', 1;
        IF @IsCurrent = 0
            THROW 50010, 'Registration is closed: section is not in the current term.', 1;

        SELECT @ExistingId = EnrollmentId, @ExistingStatus = Status
        FROM dbo.Enrollments WHERE StudentId = @StudentId AND SectionId = @SectionId;

        IF @ExistingStatus IN ('Enrolled','Completed','Failed')
            THROW 50003, 'Student already has an enrolment in this section.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Enrollments e JOIN dbo.ClassSections s ON s.SectionId = e.SectionId
                   WHERE e.StudentId = @StudentId AND s.CourseId = @CourseId
                     AND s.TermId = @TermId AND e.Status = 'Enrolled')
            THROW 50004, 'Student is already enrolled in this course (another section) this term.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Enrollments e JOIN dbo.ClassSections s ON s.SectionId = e.SectionId
                   WHERE e.StudentId = @StudentId AND s.CourseId = @CourseId AND e.Status = 'Completed')
            THROW 50005, 'Student has already passed this course.', 1;

        SELECT @Seated = COUNT(*) FROM dbo.Enrollments WHERE SectionId = @SectionId AND Status <> 'Dropped';
        IF @Seated >= @Capacity
            THROW 50006, 'Section is full.', 1;

        SELECT @CurCredits = ISNULL(SUM(c.Credits), 0)
        FROM dbo.Enrollments e
        JOIN dbo.ClassSections s ON s.SectionId = e.SectionId
        JOIN dbo.Courses c       ON c.CourseId  = s.CourseId
        WHERE e.StudentId = @StudentId AND s.TermId = @TermId AND e.Status = 'Enrolled';
        IF @CurCredits + @Credits > @MaxCredits
        BEGIN
            SET @Msg = CONCAT('Credit cap exceeded: ', @CurCredits, ' + ', @Credits, ' > ', @MaxCredits, '.');
            THROW 50007, @Msg, 1;
        END

        IF EXISTS (SELECT 1 FROM dbo.CoursePrerequisites cp
                   WHERE cp.CourseId = @CourseId
                     AND NOT EXISTS (SELECT 1 FROM dbo.Enrollments e
                                     JOIN dbo.ClassSections s ON s.SectionId = e.SectionId
                                     WHERE e.StudentId = @StudentId
                                       AND s.CourseId = cp.PrereqCourseId
                                       AND e.Status = 'Completed'))
            THROW 50008, 'Prerequisite not satisfied.', 1;

        IF EXISTS (SELECT 1 FROM dbo.FeeAccounts f
                   WHERE f.StudentId = @StudentId AND f.TermId < @TermId AND f.Outstanding > 0)
            THROW 50009, 'Registration hold: unpaid fees from an earlier term.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Enrollments e JOIN dbo.ClassSections s ON s.SectionId = e.SectionId
                   WHERE e.StudentId = @StudentId AND e.Status = 'Enrolled'
                     AND s.TermId = @TermId AND s.DayOfWeek = @Day
                     AND s.StartTime < @End AND s.EndTime > @Start)
            THROW 50011, 'Timetable clash with another enrolled section.', 1;

        IF @ExistingId IS NULL
        BEGIN
            INSERT dbo.Enrollments (StudentId, SectionId, Status) VALUES (@StudentId, @SectionId, 'Enrolled');
            SET @EnrollmentId = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE dbo.Enrollments SET Status = 'Enrolled', EnrolledAt = SYSUTCDATETIME()
            WHERE EnrollmentId = @ExistingId;                 -- trigger writes the audit row
            SET @EnrollmentId = @ExistingId;
        END

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* usp_RecordAttendanceBatch - one call marks a whole class session (TVP), upsert semantics */
CREATE OR ALTER PROCEDURE dbo.usp_RecordAttendanceBatch
    @SectionId   INT,
    @SessionDate DATE,
    @Rows        dbo.AttendanceBatchType READONLY
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        DECLARE @Updated INT = 0, @Inserted INT = 0;

        IF NOT EXISTS (SELECT 1 FROM dbo.ClassSections cs JOIN dbo.Terms t ON t.TermId = cs.TermId
                       WHERE cs.SectionId = @SectionId AND @SessionDate BETWEEN t.StartDate AND t.EndDate)
            THROW 50020, 'Section not found, or session date is outside its term.', 1;

        IF EXISTS (SELECT 1 FROM @Rows r
                   WHERE NOT EXISTS (SELECT 1 FROM dbo.Enrollments e
                                     WHERE e.EnrollmentId = r.EnrollmentId AND e.SectionId = @SectionId
                                       AND e.Status <> 'Dropped'))
            THROW 50021, 'Batch contains an enrolment that does not belong to this section.', 1;

        BEGIN TRANSACTION;

        UPDATE a SET Status = r.Status
        FROM dbo.AttendanceRecords a
        JOIN @Rows r ON r.EnrollmentId = a.EnrollmentId
        WHERE a.SessionDate = @SessionDate AND a.Status <> r.Status;
        SET @Updated = @@ROWCOUNT;

        INSERT dbo.AttendanceRecords (EnrollmentId, SessionDate, Status)
        SELECT r.EnrollmentId, @SessionDate, r.Status
        FROM @Rows r
        WHERE NOT EXISTS (SELECT 1 FROM dbo.AttendanceRecords a
                          WHERE a.EnrollmentId = r.EnrollmentId AND a.SessionDate = @SessionDate);
        SET @Inserted = @@ROWCOUNT;

        COMMIT TRANSACTION;
        SELECT @Inserted AS RowsInserted, @Updated AS RowsUpdated;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* usp_FinalizeCourseGrades - weighted score -> letter grade -> Completed/Failed, atomically per section */
CREATE OR ALTER PROCEDURE dbo.usp_FinalizeCourseGrades
    @SectionId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.ClassSections WHERE SectionId = @SectionId)
            THROW 50030, 'Section not found.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Enrollments e
                   WHERE e.SectionId = @SectionId AND e.Status = 'Enrolled'
                     AND (SELECT COUNT(*) FROM dbo.AssessmentScores a WHERE a.EnrollmentId = e.EnrollmentId)
                         < (SELECT COUNT(*) FROM dbo.GradeWeights))
            THROW 50031, 'Cannot finalize: some enrolled students are missing assessment components.', 1;

        BEGIN TRANSACTION;

        ;WITH sc AS (
            SELECT a.EnrollmentId,
                   CAST(SUM(a.MarksObtained / a.MaxMarks * w.WeightPct) AS DECIMAL(5,2)) AS Score
            FROM dbo.AssessmentScores a
            JOIN dbo.GradeWeights w ON w.Component = a.Component
            JOIN dbo.Enrollments e  ON e.EnrollmentId = a.EnrollmentId
            WHERE e.SectionId = @SectionId AND e.Status = 'Enrolled'
            GROUP BY a.EnrollmentId
        )
        UPDATE e
        SET FinalScore  = sc.Score,
            LetterGrade = g.LetterGrade,
            GradePoint  = g.GradePoint,
            Status      = CASE WHEN g.GradePoint > 0 THEN 'Completed' ELSE 'Failed' END
        FROM dbo.Enrollments e
        JOIN sc ON sc.EnrollmentId = e.EnrollmentId
        CROSS APPLY (SELECT TOP (1) gs.LetterGrade, gs.GradePoint
                     FROM dbo.GradeScale gs WHERE sc.Score >= gs.MinScore
                     ORDER BY gs.MinScore DESC) g;

        SELECT @@ROWCOUNT AS EnrollmentsFinalized;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* usp_CreateSection - rejects PARTIAL overlaps for the same faculty or room
   (the unique indexes in 01 only catch identical start times) */
CREATE OR ALTER PROCEDURE dbo.usp_CreateSection
    @CourseId INT, @TermId INT, @FacultyId INT, @SectionCode VARCHAR(5),
    @Capacity SMALLINT, @RoomCode VARCHAR(10), @DayOfWeek TINYINT,
    @StartTime TIME(0), @EndTime TIME(0),
    @SectionId INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;

        IF EXISTS (SELECT 1 FROM dbo.ClassSections WITH (UPDLOCK, HOLDLOCK)
                   WHERE TermId = @TermId AND DayOfWeek = @DayOfWeek
                     AND FacultyId = @FacultyId
                     AND StartTime < @EndTime AND EndTime > @StartTime)
            THROW 50040, 'Faculty clash: instructor already teaches an overlapping section.', 1;

        IF EXISTS (SELECT 1 FROM dbo.ClassSections WITH (UPDLOCK, HOLDLOCK)
                   WHERE TermId = @TermId AND DayOfWeek = @DayOfWeek
                     AND RoomCode = @RoomCode
                     AND StartTime < @EndTime AND EndTime > @StartTime)
            THROW 50041, 'Room clash: room is already booked for an overlapping slot.', 1;

        INSERT dbo.ClassSections (CourseId, TermId, FacultyId, SectionCode, Capacity, RoomCode, DayOfWeek, StartTime, EndTime)
        VALUES (@CourseId, @TermId, @FacultyId, @SectionCode, @Capacity, @RoomCode, @DayOfWeek, @StartTime, @EndTime);
        SET @SectionId = SCOPE_IDENTITY();

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

SELECT name, type_desc FROM sys.objects
WHERE type IN ('V','IF','P') AND is_ms_shipped = 0 ORDER BY type_desc, name;
