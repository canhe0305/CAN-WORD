using System;
using System.Linq;
using DocumentFormat.OpenXml;
using DocumentFormat.OpenXml.Packaging;
using DocumentFormat.OpenXml.Validation;

if (args.Length == 0)
{
    Console.Error.WriteLine("Supply at least one DOCX path.");
    return 2;
}

var status = 0;
var validator = new OpenXmlValidator(FileFormatVersions.Microsoft365);
foreach (var path in args)
{
    try
    {
        using var document = WordprocessingDocument.Open(path, false);
        var errors = validator.Validate(document).ToArray();
        Console.WriteLine($"{path}: {errors.Length} validation error(s)");
        foreach (var error in errors)
        {
            Console.Error.WriteLine($"{error.Part?.Uri} {error.Path?.XPath}: {error.Id} {error.Description}");
        }
        if (errors.Length != 0)
        {
            status = 1;
        }
    }
    catch (Exception error)
    {
        Console.Error.WriteLine($"{path}: {error.Message}");
        status = 1;
    }
}
return status;
