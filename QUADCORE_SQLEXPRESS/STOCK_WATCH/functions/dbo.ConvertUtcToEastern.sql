SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE FUNCTION [dbo].[ConvertUtcToEastern]
(
    @UtcDateTime DATETIME
)
RETURNS DATETIME
AS
BEGIN
    RETURN @UtcDateTime AT TIME ZONE 'UTC'
                        AT TIME ZONE 'Eastern Standard Time';
END
GO
