using Microsoft.UI.Xaml.Controls;
using Murmur.Core;
using Windows.Foundation;

namespace Murmur.App;

/// <summary>Its children left to right, on to a next row when the row is full (<see cref="FlowRows"/>).</summary>
internal sealed partial class FlowPanel : Panel
{
    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children) child.Measure(new Size(availableSize.Width, double.PositiveInfinity));
        var (_, width, height) = Rows(availableSize.Width);
        return new(width, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var places = Rows(finalSize.Width + 0.5).Places; // half a pixel for layout rounding, so the rows stay those that were measured
        for (int i = 0; i < places.Count; i++) Children[i].Arrange(new Rect(new Point(places[i].X, places[i].Y), Children[i].DesiredSize));
        return finalSize;
    }

    (IReadOnlyList<(double X, double Y)> Places, double Width, double Height) Rows(double width) =>
        FlowRows.Arrange(Children.Select(child => (child.DesiredSize.Width, child.DesiredSize.Height)).ToArray(), width);
}
