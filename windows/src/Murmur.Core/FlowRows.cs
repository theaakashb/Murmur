// Port of FlowRow.arrange in app/MeetingsUI.swift: items left to right, on to a next row when the row is full.
namespace Murmur.Core;

public static class FlowRows
{
    public const double Spacing = 8, RowSpacing = 6;

    /// <summary>Where each item goes (centred in its row's height) and the space all of them take. An item wider than <paramref name="width"/> gets a row of its own.</summary>
    public static (IReadOnlyList<(double X, double Y)> Places, double Width, double Height) Arrange(IReadOnlyList<(double Width, double Height)> sizes, double width)
    {
        var places = new (double X, double Y)[sizes.Count];
        double x = 0, y = 0, used = 0;
        for (int i = 0; i < sizes.Count;)
        {
            int first = i;
            double height = 0;
            x = 0;
            for (; i < sizes.Count && (i == first || x + sizes[i].Width <= width); i++)
            {
                places[i] = (x, 0);
                x += sizes[i].Width + Spacing;
                height = Math.Max(height, sizes[i].Height);
            }
            for (int j = first; j < i; j++) places[j].Y = y + (height - sizes[j].Height) / 2;
            used = Math.Max(used, x - Spacing);
            y += height + RowSpacing;
        }
        return (places, used, sizes.Count == 0 ? 0 : y - RowSpacing);
    }
}
